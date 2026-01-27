from __future__ import annotations

from graphlib import TopologicalSorter
from typing import TYPE_CHECKING

from clan_lib.errors import ClanError
from clan_lib.vars.generator import Comparable

if TYPE_CHECKING:
    from collections.abc import Iterable, Mapping

    from .generator import Comparable, GeneratorGraphNode


class GeneratorNotFoundError(ClanError):
    pass


class DependencyGraph[T: Comparable, N: GeneratorGraphNode]:
    """A dependency graph with support for incremental computation.

    Maintains both forward (dependencies) and reverse (dependents) edges
    to efficiently compute closures in both directions.
    """

    def __init__(self, nodes: Mapping[T, N]) -> None:
        """Initialize the graph with nodes.

        Args:
            nodes: Mapping from node keys to node objects.
                   Each node must have a 'dependencies' attribute.

        """
        self.nodes = nodes
        self._dependents = self._build_reverse_graph()

    def _build_reverse_graph(self) -> dict[T, set[T]]:
        """Build reverse dependency graph (dependents graph).

        For each node, tracks which nodes depend on it.
        This is computed once during initialization for efficiency.
        """
        dependents: dict[T, set[T]] = {}
        for node_key, node in self.nodes.items():
            for dep_key in node.dependencies:
                if dep_key not in dependents:
                    dependents[dep_key] = set()
                dependents[dep_key].add(node_key)
        return dependents

    def missing_dependency_closure(self, keys: Iterable[T]) -> set[T]:
        """Find all missing dependencies of the given nodes.

        Traverses the dependency graph to find all dependencies that don't exist.
        Does not include the requested keys themselves.

        Args:
            keys: Starting nodes to check dependencies for

        Returns:
            Set of dependency keys that don't exist

        Raises:
            GeneratorNotFoundError: If a requested key is not in the graph

        """
        closure = set(keys)
        dep_closure: set[T] = set()
        queue = list(closure)

        while queue:
            gen_key = queue.pop(0)
            if gen_key not in self.nodes:
                msg = f"Requested generator {gen_key} not found"
                raise GeneratorNotFoundError(msg)

            for dep_key in self.nodes[gen_key].dependencies:
                if (
                    dep_key not in closure
                    and dep_key in self.nodes
                    and not self.nodes[dep_key].exists
                ):
                    dep_closure.add(dep_key)
                    queue.append(dep_key)

        return dep_closure

    def add_missing_dependencies(self, keys: Iterable[T]) -> set[T]:
        """Add all missing dependencies to the given set of keys.

        Args:
            keys: Starting nodes

        Returns:
            Original keys plus all missing dependencies

        """
        closure = set(keys)
        return self.missing_dependency_closure(closure) | closure

    def transitive_dependents(self, keys: Iterable[T]) -> set[T]:
        """Find all nodes that transitively depend on the given nodes.

        Uses the precomputed reverse graph for efficiency.

        Args:
            keys: Starting nodes

        Returns:
            All nodes that depend (directly or indirectly) on the given nodes,
            including the original keys

        """
        closure = set(keys)
        queue = list(closure)

        while queue:
            gen_key = queue.pop(0)
            for dep_key_comp in self._dependents.get(gen_key, []):
                if dep_key_comp not in closure:
                    closure.add(dep_key_comp)
                    queue.append(dep_key_comp)

        return closure

    def toposort(self, keys: Iterable[T]) -> list[N]:
        """Return nodes in topological order (dependencies before dependents).

        Args:
            keys: Nodes to sort

        Returns:
            List of nodes in dependency order

        """
        closure = set(keys)

        # Build dependency graph for just the closure
        final_dep_graph = {}
        for gen_key in sorted(closure, key=lambda k: k.key()):
            deps = set(self.nodes[gen_key].dependencies) & closure
            final_dep_graph[gen_key] = deps

        sorter = TopologicalSorter(final_dep_graph)
        result = list(sorter.static_order())
        return [self.nodes[gen_key] for gen_key in result]

    def all_missing_closure(self, keys: Iterable[T]) -> list[N]:
        """Find all incomplete nodes and their dependents, in topological order.

        A node is incomplete if it doesn't exist. This method finds all such nodes
        and includes all nodes that depend on them (which need to be rebuilt).

        Args:
            keys: Nodes to check

        Returns:
            List of nodes in topological order that are either missing or
            depend on missing nodes

        """
        # Collect all generators that are missing from disk
        closure: set[T] = {
            gen_key for gen_key in keys if not self.nodes[gen_key].exists
        }
        closure = self.transitive_dependents(closure)
        return self.toposort(closure)

    def requested_closure(self, keys: Iterable[T]) -> list[N]:
        """Build closure for requested nodes including missing dependencies and dependents.

        This is the main entry point for incremental builds. It computes:
        1. The requested nodes
        2. Any missing dependencies (that need to be built first)
        3. Any nodes that depend on the requested nodes (that need rebuilding)

        Args:
            keys: Requested nodes to process

        Returns:
            List of nodes in topological order that need to be processed

        """
        closure = set(keys)

        # Extend the graph to include all dependencies which are not on disk
        closure = self.add_missing_dependencies(closure)

        # Extend the graph to include all dependents of the current closure
        closure = self.transitive_dependents(closure)

        return self.toposort(closure)

# TODO: Remove in favour of class. Avoid duplicate computation of graphs
# Backward compatibility: keep module-level functions that delegate to the class
def requested_closure[T: Comparable, N: GeneratorGraphNode](
    requested_generators: Iterable[T],
    generators: Mapping[T, N],
) -> list[N]:
    """Backward compatibility wrapper for requested_closure."""
    graph = DependencyGraph(generators)
    return graph.requested_closure(requested_generators)


def all_missing_closure[T: Comparable, N: GeneratorGraphNode](
    requested_generators: Iterable[T],
    generators: Mapping[T, N],
) -> list[N]:
    """Backward compatibility wrapper for all_missing_closure."""
    graph = DependencyGraph(generators)
    return graph.all_missing_closure(requested_generators)
