Evidence for the game screen recorder (Windows, debug build, the addon fetched by `tools/fetch_call_recorder.sh`).

- `test_call_recorder.log`: `godot --headless --path . -s tests/test_call_recorder.gd` (real recorder script, fake encoder and hub).
- `recording-badge-640x360.png`: a raid with REC and Stop showing, from a windowed probe with the tests' fake encoder.
- `frame-from-uploaded-segment.png`, `fake-hub-requests.log`: a windowed run against a hub on 127.0.0.1 with the real encoder; the frame is taken from an uploaded segment.
- `frame-time.txt`: a windowed probe measuring frame time with recording off and on. The probe script is not committed.

The badge was moved under the minimap after the frame-time and hub runs; that does not change what is encoded or uploaded.
