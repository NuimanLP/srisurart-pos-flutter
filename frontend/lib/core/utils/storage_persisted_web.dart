import 'dart:js_interop';

@JS('__POS_STORAGE_PERSISTED__')
external JSAny? get _answer;

/// Null until the browser has answered.
bool? storagePersisted() {
  final answer = _answer;
  return answer.isA<JSBoolean>() ? (answer as JSBoolean).toDart : null;
}
