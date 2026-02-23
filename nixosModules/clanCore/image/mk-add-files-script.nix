# mkAddFilesScript: Generate a shell script with standardized argparse
# for injecting extra files into a built image.
#
# All image format scripts share the same CLI interface:
#   --source <path>   Path to the original built image (read-only)
#   --output <path>   Path for the modified output image
#   --extra-path <local-source> <target-path>
#                     Repeatable; maps a local file/directory to a
#                     target filesystem path inside the image
#
# Usage:
#   mkAddFilesScript {
#     name = "iso-add-files";
#     runtimeInputs = [ pkgs.xorriso ];
#     body = ''
#       # $source_image, $output_image, and $extra_paths are available
#       ...
#     '';
#   }
{ pkgs }:
{
  name,
  runtimeInputs ? [ ],
  body,
}:
pkgs.writeShellApplication {
  inherit name runtimeInputs;
  text = ''
    source_image=""
    output_image=""
    extra_paths=()

    while [[ $# -gt 0 ]]; do
      case "$1" in
        --source)
          source_image="$2"
          shift 2
          ;;
        --output)
          output_image="$2"
          shift 2
          ;;
        --extra-path)
          extra_paths+=("$2" "$3")
          shift 3
          ;;
        --)
          shift
          break
          ;;
        -*)
          echo "Unknown option: $1" >&2
          exit 1
          ;;
        *)
          echo "Unexpected argument: $1" >&2
          exit 1
          ;;
      esac
    done

    if [[ -z "$source_image" ]]; then
      echo "Error: --source is required" >&2
      exit 1
    fi

    if [[ -z "$output_image" ]]; then
      echo "Error: --output is required" >&2
      exit 1
    fi

    ${body}
  '';
}
