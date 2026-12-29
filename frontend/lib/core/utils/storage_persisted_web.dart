import 'dart:js_interop';

@JS('__POS_STORAGE_PERSISTED__')
external JSAny? get _answer;

/// Null until the browser has answered.
bool? storagePersisted() => switch (_answer) {
  final JSBoolean b => b.toDart,
  _ => null,
};
