import copy
import dataclasses
import importlib
import inspect
import pathlib
from dataclasses import MISSING
from enum import EnumType
from inspect import get_annotations
from types import NoneType, UnionType
from typing import (
    Annotated,
    Any,
    ForwardRef,
    Literal,
    NewType,
    NotRequired,
    ReadOnly,
    Required,
    TypeAliasType,
    TypeVar,
    Union,
    get_args,
    get_origin,
    is_typeddict,
)

from clan_lib.api.serde import dataclass_to_dict
from clan_lib.nix_models.typing import AnyJson

# Annotation constants
TUPLE_KEY_VALUE_PAIR_LENGTH = (
    2  # Expected length for tuple annotations like ("key", value)
)


class JSchemaTypeError(Exception):
    pass


# Inspect the fields of the parameterized type
def inspect_dataclass_fields(t: type) -> dict[TypeVar, type]:
    """Returns a map of type variables to actual types for a parameterized type."""
    origin = get_origin(t)
    type_args = get_args(t)
    if origin is None:
        return {}

    type_params = origin.__parameters__
    # Create a map from type parameters to actual type arguments
    return dict(zip(type_params, type_args, strict=False))


def apply_annotations(schema: dict[str, Any], annotations: list[Any]) -> dict[str, Any]:
    """Add metadata from typing.annotations to the json Schema.

    The annotations can be a dict, a tuple, or a string and is directly applied to the schema as shown below.
    No further validation is done, the caller is responsible for following json-schema.

    Examples
    --------
    ```python
    # String annotation
    Annotated[int, "This is an int"] -> {"type": "integer", "description": "This is an int"}

    # Dict annotation
    Annotated[int, {"minimum": 0, "maximum": 10}] -> {"type": "integer", "minimum": 0, "maximum": 10}

    # Tuple annotation
    Annotated[int, ("minimum", 0)] -> {"type": "integer", "minimum": 0}
    ```

    """
    for annotation in annotations:
        if isinstance(annotation, dict):
            # Assuming annotation is a dict that can directly apply to the schema
            schema.update(annotation)
        elif (
            isinstance(annotation, tuple)
            and len(annotation) == TUPLE_KEY_VALUE_PAIR_LENGTH
        ):
            # Assuming a tuple where first element is a keyword (like 'minLength') and the second is the value
            schema[annotation[0]] = annotation[1]
        elif isinstance(annotation, str):
            # String annotations can be used for description
            schema.update({"description": f"{annotation}"})
    return schema


def is_typed_dict(t: type) -> bool:
    return is_typeddict(t)


# Function to get member names and their types
def get_typed_dict_fields(typed_dict_class: type, scope: list[str]) -> dict[str, type]:
    """Retrieve member names and their types from a TypedDict."""
    if not hasattr(typed_dict_class, "__annotations__"):
        msg = f"{typed_dict_class} is not a TypedDict."
        raise JSchemaTypeError(msg, scope)
    return get_annotations(typed_dict_class)


def is_type_in_union(union_type: type | UnionType, target_type: type) -> bool:
    if get_origin(union_type) is UnionType:
        return any(issubclass(arg, target_type) for arg in get_args(union_type))
    return union_type == target_type


def is_total(typed_dict_class: type) -> bool:
    """Check if a TypedDict has total=true.

    See https://typing.readthedocs.io/en/latest/spec/typeddict.html#interaction-with-total-false
    """
    return getattr(typed_dict_class, "__total__", True)  # Default to True if not set


def _dataclass_to_schema(
    t: Any,
    scope: list[str],
    type_map: dict[TypeVar, type],
) -> dict:
    """Convert a dataclass type to a JSON Schema dict."""
    fields = dataclasses.fields(t)
    properties = {}
    for f in fields:
        if f.name.startswith("_"):
            continue
        if isinstance(f.type, str):
            msg = f"Expected field type to be a type, got {f.type}, Have you imported `from __future__ import annotations`?"
            raise JSchemaTypeError(msg)
        properties[f.metadata.get("alias", f.name)] = type_to_dict(
            f.type,
            [*scope, f"{t.__name__}.{f.name}"],  # type: ignore[union-attr]
            type_map,  # type: ignore[misc]
        )

    required_fields = {
        f.name
        for f in fields
        # If first item is return, we are dealing with the return type
        if next(iter(scope), None) == "return"
        or (f.default is MISSING and f.default_factory is MISSING)
    }

    return {
        "type": "object",
        "properties": properties,
        "required": sorted(required_fields),
        # Dataclasses can only have the specified properties
        "additionalProperties": False,
    }


def _typed_dict_to_schema(
    t: Any,
    scope: list[str],
    type_map: dict[TypeVar, type],
) -> dict:
    """Convert a TypedDict type to a JSON Schema dict."""
    dict_fields = get_typed_dict_fields(t, scope)
    dict_properties: dict = {}
    explicit_optional: set[str] = set()
    explicit_required: set[str] = set()
    for field_name, field_type in dict_fields.items():
        if get_origin(field_type) is NotRequired:
            explicit_optional.add(field_name)
        if get_origin(field_type) is Required:
            explicit_required.add(field_name)

        dict_properties[field_name] = type_to_dict(
            field_type,
            [*scope, f"{t.__name__}.{field_name}"],
            type_map,
        )

    optional = set(dict_fields) - explicit_optional
    return {
        "type": "object",
        "properties": dict_properties,
        "required": sorted(optional) if is_total(t) else sorted(explicit_required),
        "additionalProperties": False,
    }


def _generic_type_to_schema(
    t: Any,
    scope: list[str],
    type_map: dict[TypeVar, type],
) -> dict:
    """Convert a parameterized generic type (list[X], dict[K,V], etc.) to JSON Schema."""
    origin = get_origin(t)

    if origin is None:
        msg = f"{scope} Unhandled Type: "
        raise JSchemaTypeError(msg, origin)

    if origin is Literal:
        return {
            "type": "string",
            "enum": list(get_args(t)),  # assumes all args are strings
        }

    if origin is Annotated:
        base_type, *metadata = get_args(t)
        schema = type_to_dict(base_type, scope)
        return apply_annotations(schema, metadata)

    # Sequences and TypedDict field wrappers both just recurse into the first arg
    if origin in {list, set, frozenset, tuple}:
        return {
            "type": "array",
            "items": type_to_dict(t.__args__[0], scope, type_map),
        }

    if origin in {NotRequired, Required, ReadOnly}:
        return type_to_dict(t.__args__[0], scope, type_map)

    if issubclass(origin, dict):
        value_type = t.__args__[1]
        additional = (
            True if value_type is Any else type_to_dict(value_type, scope, type_map)
        )
        return {"type": "object", "additionalProperties": additional}

    # Generic dataclass with type parameters — mimic TypeVar scoping via a stack
    if dataclasses.is_dataclass(origin):
        new_map = copy.deepcopy(type_map)
        new_map.update(inspect_dataclass_fields(t))
        return type_to_dict(origin, scope, new_map)

    msg = f"{scope} - Error api type not yet supported {t!s}"
    raise JSchemaTypeError(msg)


_PRIMITIVE_TYPE_MAP: dict[type, str] = {
    str: "string",
    int: "integer",
    float: "number",
    bool: "boolean",
    object: "object",
    NoneType: "null",
}


def _concrete_type_to_schema(t: type, scope: list[str]) -> dict:
    """Convert a concrete (non-generic) type to JSON Schema."""
    schema_type = _PRIMITIVE_TYPE_MAP.get(t)
    if schema_type is not None:
        return {"type": schema_type}

    if type(t) is EnumType:
        return {
            "type": "string",
            "enum": [dataclass_to_dict(t(value)) for value in t],  # type: ignore[var-annotated]
        }

    if t is Any:
        msg = f"{' '.join(scope)} - Usage of the Any type is not supported for API functions. In: {scope}"
        raise JSchemaTypeError(msg)

    if t is pathlib.Path:
        return {"type": "string"}

    if t is dict:
        msg = f"{' '.join(scope)} - Generic 'dict' type not supported. Use dict[str, Any] or any more expressive type."
        raise JSchemaTypeError(msg)

    msg = f"{' '.join(scope)} - Basic type '{t!s}' is not supported"
    raise JSchemaTypeError(msg)


def _forward_ref_to_schema(
    t: ForwardRef,
    scope: list[str],
    type_map: dict[TypeVar, type],
    narrow_unsupported_union_types: bool,
) -> dict:
    """Resolve a ForwardRef and convert it to JSON Schema."""
    module_name = getattr(t, "__forward_module__", None)
    type_name = getattr(t, "__forward_arg__", None)

    if module_name and type_name:
        try:
            module = importlib.import_module(module_name)
            namespace = {**vars(module), "__builtins__": __builtins__}
            resolved_type = eval(type_name, namespace)  # noqa: S307
            return type_to_dict(
                resolved_type, scope, type_map, narrow_unsupported_union_types
            )
        except (ImportError, NameError, AttributeError, SyntaxError) as e:
            msg = f"{' '.join(scope)} - Could not resolve ForwardRef('{type_name}', module='{module_name}'): {e}"
            raise JSchemaTypeError(msg) from e

    msg = f"{' '.join(scope)} - ForwardRef without module or type name: {t}"
    raise JSchemaTypeError(msg)


def _union_to_schema(
    t: Any,
    scope: list[str],
    type_map: dict[TypeVar, type],
    narrow_unsupported_union_types: bool,
) -> dict:
    """Convert a Union type to JSON Schema (oneOf)."""
    supported = []
    for arg in get_args(t):
        try:
            supported.append(
                type_to_dict(arg, scope, type_map, narrow_unsupported_union_types),
            )
        except JSchemaTypeError:
            if narrow_unsupported_union_types:
                continue
            raise

    if len(supported) == 0:
        msg = f"{' '.join(scope)} - No supported types in Union {t!s}, type_map: {type_map}"
        raise JSchemaTypeError(msg)
    if len(supported) == 1:
        return supported[0]
    return {"oneOf": supported}


def _unwrap_indirect_type(
    t: Any,
    scope: list[str],
    type_map: dict[TypeVar, type],
    narrow_unsupported_union_types: bool,
) -> dict | None:
    """Resolve TypeVar, NewType, and TypeAliasType by recursing into the underlying type.

    Returns None if `t` is not one of these wrapper types.
    """
    if isinstance(t, TypeVar):
        resolved = type_map.get(t)
        if not resolved:
            msg = f"{' '.join(scope)} - TypeVar {t} not found in type_map, map: {type_map}"
            raise JSchemaTypeError(msg)
        return type_to_dict(resolved, scope, type_map)

    if isinstance(t, NewType):
        return type_to_dict(t.__supertype__, scope, type_map)

    if isinstance(t, TypeAliasType):
        if t is AnyJson:
            return {}
        return type_to_dict(
            t.__value__, scope, type_map, narrow_unsupported_union_types
        )

    return None


def _resolve_sentinel_type(t: Any, scope: list[str]) -> dict | None:
    """Return a fixed schema for sentinel types (None, string annotations, Unknown).

    Returns None if `t` is not a sentinel type.
    """
    if t is None:
        return {"type": "null"}
    if isinstance(t, str):
        if t == "JSONValue":
            return {}  # Permissive schema — recursive type can't use $ref here
        msg = f"{' '.join(scope)} - String type annotation '{t}' cannot be resolved. This may indicate a forward reference or recursive type."
        raise JSchemaTypeError(msg)
    if inspect.isclass(t) and t.__name__ == "Unknown":
        return {}
    return None


def type_to_dict(
    t: Any,
    scope: list[str] | None = None,
    type_map: dict[TypeVar, type] | None = None,
    narrow_unsupported_union_types: bool = False,
) -> dict:
    if scope is None:
        scope = []
    if type_map is None:
        type_map = {}

    # Sentinel types that map to a fixed schema
    sentinel = _resolve_sentinel_type(t, scope)
    if sentinel is not None:
        return sentinel

    # Structured types (dataclass, TypedDict)
    if dataclasses.is_dataclass(t):
        return _dataclass_to_schema(t, scope, type_map)
    if is_typed_dict(t):
        return _typed_dict_to_schema(t, scope, type_map)

    # Union types
    origin = get_origin(t)
    if type(t) is UnionType or origin is Union:
        return _union_to_schema(t, scope, type_map, narrow_unsupported_union_types)

    # Indirect type wrappers (TypeVar, NewType, TypeAliasType)
    unwrapped = _unwrap_indirect_type(
        t, scope, type_map, narrow_unsupported_union_types
    )
    if unwrapped is not None:
        return unwrapped

    return _dispatch_by_metatype(t, scope, type_map, narrow_unsupported_union_types)


def _dispatch_by_metatype(
    t: Any,
    scope: list[str],
    type_map: dict[TypeVar, type],
    narrow_unsupported_union_types: bool,
) -> dict:
    """Dispatch to the correct schema converter based on the Python metatype of `t`."""
    # Parameterized generics (list[X], dict[K,V], Annotated, etc.)
    if hasattr(t, "__origin__"):
        return _generic_type_to_schema(t, scope, type_map)

    # Concrete types (str, int, bool, Enum, Path, etc.)
    if isinstance(t, type):
        return _concrete_type_to_schema(t, scope)

    # Forward references
    if isinstance(t, ForwardRef):
        return _forward_ref_to_schema(
            t, scope, type_map, narrow_unsupported_union_types
        )

    msg = f"{' '.join(scope)} - Type '{t!s}' is not supported"
    raise JSchemaTypeError(msg)
