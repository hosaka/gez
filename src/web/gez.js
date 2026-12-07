// What gez needs from the browser that emscripten doesn't give it

addToLibrary({
  $gezStorage: { ready: false, syncing: false, lastSync: 0, roms: '' },
  $gezPicked: [],

  // A ROM dropped on the page goes where emscripten's GLFW puts it, which is made a link to the
  // ROMs that are kept, so a ROM's save is kept beside it however it got there.
  gez_mount_storage__deps: ['$FS', '$IDBFS', '$UTF8ToString', '$gezStorage', 'gez_set_hidden'],
  gez_mount_storage: (home, roms) => {
    home = UTF8ToString(home);
    gezStorage.roms = UTF8ToString(roms);
    FS.mkdirTree(home);
    FS.mount(IDBFS, {}, home);
    // reading it from IndexedDB leaves out whatever's made before then
    FS.syncfs(true, (err) => {
      if (err) console.error("gez can't read its files from IndexedDB", err);
      FS.symlink(gezStorage.roms, '/.glfw_dropped_files');
      gezStorage.ready = true;
    });
    const keep = () => FS.syncfs(false, () => {});
    addEventListener('pagehide', keep);
    document.addEventListener('visibilitychange', () => {
      const hidden = document.visibilityState === 'hidden';
      _gez_set_hidden(hidden);
      if (hidden) keep();
    });
  },

  gez_storage_ready__deps: ['$gezStorage'],
  gez_storage_ready: () => gezStorage.ready,

  // IDBFS only writes to IndexedDB when it's asked to, and a sync walks every file, so it's asked
  // every couple of seconds rather than every frame
  gez_keep_storage__deps: ['$FS', '$gezStorage'],
  gez_keep_storage: () => {
    const now = performance.now();
    if (!gezStorage.ready || gezStorage.syncing || now - gezStorage.lastSync < 2000) return;
    gezStorage.syncing = true;
    gezStorage.lastSync = now;
    FS.syncfs(false, (err) => {
      if (err) console.error("gez can't write its files to IndexedDB", err);
      gezStorage.syncing = false;
    });
  },

  // The browser lets a page open its file picker for a short while after it's been clicked,
  // which the frame that saw the click is still in
  gez_pick_rom__deps: ['$FS', '$gezStorage', '$gezPicked'],
  gez_pick_rom: () => {
    const input = document.createElement('input');
    input.type = 'file';
    input.accept = '.gb,.gbc';
    input.hidden = true;
    input.addEventListener('change', async () => {
      input.remove();
      const file = input.files[0];
      if (!file) return;
      const path = `${gezStorage.roms}/${file.name.replace(/\//g, '_')}`;
      // anything else is only named, for gez to say why it can't load it
      if (/\.gbc?$/i.test(file.name)) FS.writeFile(path, new Uint8Array(await file.arrayBuffer()));
      gezPicked.push(path);
    });
    input.addEventListener('cancel', () => input.remove());
    document.body.append(input);
    input.click();
  },

  gez_take_picked__deps: ['$gezPicked', '$stringToUTF8', '$lengthBytesUTF8'],
  gez_take_picked: (buffer, size) => {
    const path = gezPicked.shift();
    if (path === undefined || lengthBytesUTF8(path) >= size) return 0;
    return stringToUTF8(path, buffer, size);
  },

  gez_prefers_dark: () => matchMedia('(prefers-color-scheme: dark)').matches,

  // A key with Ctrl that's gez's shortcut is kept from the browser, which would take it for its
  // own, and gez says which it takes. Ctrl and Shift is always the browser's, for its developer
  // tools.
  gez_share_shortcuts__deps: ['$GLFW', 'gez_takes_shortcut'],
  gez_share_shortcuts: () => {
    addEventListener('keydown', (event) => {
      if (!event.ctrlKey || event.shiftKey || event.altKey || event.metaKey) return;
      const key = GLFW.DOMToGLFWKeyCode(event.keyCode);
      if (key >= 0 && _gez_takes_shortcut(key)) event.preventDefault();
    });
  },
});
