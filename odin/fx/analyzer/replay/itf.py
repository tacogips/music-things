"""Decode a Quint ITF trace and pass its observations to the replay binary."""
import json
import pathlib
import subprocess
import sys


def integer(value):
    if not isinstance(value, dict) or set(value) != {'#bigint'}:
        raise ValueError('expected ITF bigint')
    text = value['#bigint']
    if not isinstance(text, str) or not text or str(int(text)) != text:
        raise ValueError('invalid ITF bigint')
    return int(text)


def main():
    if len(sys.argv) != 4:
        raise ValueError('usage: itf.py trace.itf.json normalized.json replay-binary')
    with open(sys.argv[1]) as f:
        trace = json.load(f)
    if trace.get('vars') != ['s'] or not isinstance(trace.get('states'), list) or not trace['states']:
        raise ValueError('invalid ITF states')
    fields = ('size', 'slot', 'history', 'clamped', 'write_start', 'write_end', 'cursor',
              'previous_slot', 'previous_history', 'previous_clamped', 'previous_cursor')
    rows = []
    for index, entry in enumerate(trace['states']):
        s = entry['s']
        row = {key: integer(s[key]) for key in fields}
        for key in ('valid', 'cursor_written'):
            if type(s[key]) is not bool:
                raise ValueError(f'invalid {key} at {index}')
            row[key] = s[key]
        row['op'] = s['op']
        if row['op'] not in ('init', 'process', 'reset') or (row['op'] == 'init') != (index == 0):
            raise ValueError(f'invalid operation at {index}')
        if not (0 <= row['size'] <= 513 and 0 <= row['slot'] < 16 and 0 <= row['history'] < 512 and row['clamped'] >= 0 and -1 <= row['cursor'] < 16 and 0 <= row['write_start'] <= row['write_end'] <= 512):
            raise ValueError(f'invalid bounds at {index}')
        if index == 0:
            initial = {'size': 0, 'slot': 0, 'history': 0, 'clamped': 0,
                       'write_start': 0, 'write_end': 0, 'cursor': -1,
                       'previous_slot': 0, 'previous_history': 0,
                       'previous_clamped': 0, 'previous_cursor': -1,
                       'valid': True, 'cursor_written': False}
            if any(row[k] != v for k, v in initial.items()):
                raise ValueError('invalid initial state')
        else:
            prev = rows[-1]
            if any(row['previous_' + k] != prev[k] for k in ('slot', 'history', 'clamped', 'cursor')):
                raise ValueError(f'invalid previous state at {index}')
            if row['op'] == 'reset' and (row['size'] != 0 or not row['valid'] or row['write_start'] != 0 or row['write_end'] != 0 or row['cursor_written']):
                raise ValueError(f'invalid reset observation at {index}')
            if row['op'] == 'process' and (row['write_start'] != prev['slot'] * 32 or row['write_end'] > max(row['write_start'], row['size']) or row['write_end'] > row['write_start'] + 32 or row['cursor_written'] != (row['valid'] and row['size'] == 513) or (not row['valid'] and row['write_end'] != row['write_start'])):
                raise ValueError(f'invalid process observation at {index}')
        rows.append(row)
    pathlib.Path(sys.argv[2]).write_text(json.dumps(rows))
    return subprocess.call([sys.argv[3], sys.argv[2]])


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (ValueError, KeyError, TypeError, OSError, json.JSONDecodeError) as exc:
        print(f'invalid trace: {exc}', file=sys.stderr)
        sys.exit(2)
