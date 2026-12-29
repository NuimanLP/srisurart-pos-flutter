// Has the browser promised not to throw this app's data away by itself? Asked
// on boot by initStoragePersistence() in web/index.html; this reads its answer.
// Non-web: null, the app's own files are not at a browser's mercy.
// The web version is storage_persisted_web.dart.

export 'storage_persisted_io.dart'
    if (dart.library.js_interop) 'storage_persisted_web.dart';
