"""The mode flag of a check's unoptimized build: -o:none, or none at all in the release check."""
import sys
import check_modes

if __name__ == "__main__":
    try:
        check_modes.release()
    except ValueError as error:
        print(error, file=sys.stderr)
        sys.exit(2)
PLAIN = [] if check_modes.release() else ["-o:none"]
if __name__ == "__main__":
    print(" ".join(PLAIN))
