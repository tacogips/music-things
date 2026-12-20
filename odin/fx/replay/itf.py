"""Convert Quint ITF states to replay rows and execute the native replay."""
import json
import pathlib
import subprocess
import sys


def main():
    trace = json.loads(pathlib.Path(sys.argv[1]).read_text())
    if trace.get('vars') != ['s'] or not trace.get('states'):
        raise ValueError('invalid ITF trace')
    rows = []
    integers = ('inputKind', 'index', 'value', 'kind', 'a', 'b', 'left', 'right')
    for entry in trace['states']:
        state = entry['s']
        row = {k: int(state[k]['#bigint']) for k in integers}
        row.update({k: state[k] for k in ('op', 'name', 'ok')})
        rows.append(row)
    pathlib.Path(sys.argv[2]).write_text(json.dumps(rows))
    return subprocess.call([sys.argv[3], sys.argv[2]])


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (IndexError, KeyError, TypeError, ValueError, OSError) as exc:
        print(f'invalid trace: {exc}', file=sys.stderr)
        sys.exit(2)
