{{flutter_js}}
{{flutter_build_config}}

// No offline cache: every visit loads the newest version.
if ('serviceWorker' in navigator) {
  navigator.serviceWorker.getRegistrations()
    .then((rs) => rs.forEach((r) => r.unregister()))
    .catch(() => {});
}
_flutter.loader.load();
