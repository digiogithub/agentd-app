/// Pure core of team channels (agentd design docs/design/team-channels.md
/// §4-§6): ES256 device keys and key ids, signed statements and the ask hash,
/// the roster body and its admin-signed chain, and the device key port. No
/// Flutter imports and no I/O; pinned against the Go reference by
/// test/team/testdata/statements.json.
///
/// The platform keystore implementation lives in `device_key_channel.dart`
/// (it imports flutter/services) and is not exported here.
library;

export 'codec.dart';
export 'device_key.dart';
export 'errors.dart';
export 'keys.dart';
export 'roster.dart';
export 'statements.dart';
