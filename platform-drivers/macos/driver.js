/* Still platform driver: JXA and AppKit supplied by macOS. No Swift toolchain. */
ObjC.import('AppKit');
ObjC.import('CoreFoundation');
ObjC.import('CoreGraphics');

function displayIdentity(displayID) {
  var uuid = $.CGDisplayCreateUUIDFromDisplayID(displayID);
  if (!uuid || (typeof uuid.isNil === 'function' && uuid.isNil())) {
    return 'display-' + String(displayID);
  }
  // Keep this opaque JXA Ref alive until this short-lived driver exits.
  // Passing it to CFRelease crashes osascript on Intel macOS 15.8.3, including
  // otherwise read-only probe/listDisplays calls.
  // Reading bytes also avoids reporting the literal "[object Ref]" as an ID.
  var bytes = $.CFUUIDGetUUIDBytes(uuid);
  var hex = [];
  for (var index = 0; index < 16; index++) {
    var byte = Number(bytes['byte' + index]);
    if (!Number.isInteger(byte) || byte < 0 || byte > 255) {
      return 'display-' + String(displayID);
    }
    hex.push(('0' + byte.toString(16)).slice(-2));
  }
  return hex.slice(0, 4).join('') + '-' + hex.slice(4, 6).join('') + '-' +
    hex.slice(6, 8).join('') + '-' + hex.slice(8, 10).join('') + '-' + hex.slice(10).join('');
}

function screens() {
  var values = $.NSScreen.screens;
  var result = [];
  var seen = {};
  for (var index = 0; index < Number(values.count); index++) {
    var screen = values.objectAtIndex(index);
    var number = screen.deviceDescription.objectForKey('NSScreenNumber');
    var legacy = String(ObjC.unwrap(number));
    var identity = displayIdentity(Number(ObjC.unwrap(number)));
    if (!identity || Object.prototype.hasOwnProperty.call(seen, identity)) continue;
    seen[identity] = true;
    result.push({screen: screen, id: identity, legacy: legacy});
  }
  return result;
}

var snapshotLimit = 512 * 1024;
var colorArchiveLimit = 64 * 1024;

function objectFields(value, allowed, required, label) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) {
    throw new Error(label + ' must be an object');
  }
  Object.keys(value).forEach(function(key) {
    if (allowed.indexOf(key) === -1) throw new Error('Unsupported ' + label + ' field: ' + key);
  });
  required.forEach(function(key) {
    if (!Object.prototype.hasOwnProperty.call(value, key)) throw new Error('Missing ' + label + ' field: ' + key);
  });
}

function absolutePath(path, label) {
  if (typeof path !== 'string' || path[0] !== '/' || path.indexOf('\0') !== -1 || path.length > 32768) {
    throw new Error(label + ' must be an absolute local path');
  }
  return path;
}

function validImage(path) {
  absolutePath(path, 'Wallpaper image');
  var isDir = Ref();
  if (!$.NSFileManager.defaultManager.fileExistsAtPathIsDirectory(path, isDir) || isDir[0]) {
    throw new Error('Wallpaper image must be an existing regular file');
  }
  var image = $.NSImage.alloc.initWithContentsOfFile(path);
  if (!image || image.isNil() || !image.isValid) throw new Error('Wallpaper image is unavailable or invalid');
  return $.NSURL.fileURLWithPath(path);
}

function encodedColor(color) {
  if (!color.isKindOfClass($.NSColor.class)) throw new Error('Unsupported desktop fill color');
  var error = Ref();
  var data = $.NSKeyedArchiver.archivedDataWithRootObjectRequiringSecureCodingError(color, true, error);
  if (!data || data.isNil() || Number(data.length) > colorArchiveLimit) {
    throw new Error('Desktop fill color cannot be captured safely');
  }
  return {type: 'nscolor', encoding: 'secure-keyed-archive-v1',
    data: String(ObjC.unwrap(data.base64EncodedStringWithOptions(0)))};
}

function decodedColor(value) {
  objectFields(value, ['type', 'encoding', 'data'], ['type', 'encoding', 'data'], 'fill color');
  if (value.type !== 'nscolor' || value.encoding !== 'secure-keyed-archive-v1' ||
      typeof value.data !== 'string' || value.data.length === 0 ||
      value.data.length > Math.ceil(colorArchiveLimit / 3) * 4 ||
      !/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(value.data)) {
    throw new Error('Invalid desktop fill color archive');
  }
  var data = $.NSData.alloc.initWithBase64EncodedStringOptions(value.data, 0);
  if (!data || data.isNil() || Number(data.length) > colorArchiveLimit) {
    throw new Error('Invalid desktop fill color data');
  }
  var error = Ref();
  // Decode only NSColor, preserving its original color space and dynamic value.
  var color = $.NSKeyedUnarchiver.unarchivedObjectOfClassFromDataError($.NSColor.class, data, error);
  if (!color || color.isNil() || !color.isKindOfClass($.NSColor.class)) {
    throw new Error('Unsupported desktop fill color archive');
  }
  return color;
}

function encodedOptions(options) {
  var result = {};
  if (!options || options.isNil()) return result;
  var keys = options.allKeys;
  for (var index = 0; index < Number(keys.count); index++) {
    var key = keys.objectAtIndex(index);
    var name = String(ObjC.unwrap(key));
    var value = options.objectForKey(key);
    if (name === String(ObjC.unwrap($.NSWorkspaceDesktopImageScalingKey))) {
      var scaling = Number(ObjC.unwrap(value));
      // NSWorkspace does not support NSImageScaleProportionallyDown (0).
      if (!value.isKindOfClass($.NSNumber.class) || !Number.isInteger(scaling) || scaling < 1 || scaling > 3) {
        throw new Error('Unsupported desktop scaling value');
      }
      result.scaling = scaling;
    } else if (name === String(ObjC.unwrap($.NSWorkspaceDesktopImageAllowClippingKey))) {
      var clipping = ObjC.unwrap(value);
      if (!value.isKindOfClass($.NSNumber.class) ||
          (clipping !== true && clipping !== false && clipping !== 0 && clipping !== 1)) {
        throw new Error('Unsupported desktop clipping value');
      }
      result.allowClipping = Boolean(clipping);
    } else if (name === String(ObjC.unwrap($.NSWorkspaceDesktopImageFillColorKey))) {
      result.fillColor = encodedColor(value);
    } else {
      throw new Error('Exact desktop snapshot cannot encode AppKit option: ' + name);
    }
  }
  return result;
}

function decodedOptions(value) {
  objectFields(value, ['scaling', 'allowClipping', 'fillColor'], [], 'desktop options');
  var result = $.NSMutableDictionary.alloc.init;
  if (Object.prototype.hasOwnProperty.call(value, 'scaling')) {
    if (!Number.isInteger(value.scaling) || value.scaling < 1 || value.scaling > 3) {
      throw new Error('Invalid desktop scaling value');
    }
    result.setObjectForKey($(value.scaling), $.NSWorkspaceDesktopImageScalingKey);
  }
  if (Object.prototype.hasOwnProperty.call(value, 'allowClipping')) {
    if (typeof value.allowClipping !== 'boolean') throw new Error('Invalid desktop clipping value');
    result.setObjectForKey($(value.allowClipping), $.NSWorkspaceDesktopImageAllowClippingKey);
  }
  if (Object.prototype.hasOwnProperty.call(value, 'fillColor')) {
    result.setObjectForKey(decodedColor(value.fillColor), $.NSWorkspaceDesktopImageFillColorKey);
  }
  return result;
}

function currentDesktopState(displays) {
  var workspace = $.NSWorkspace.sharedWorkspace;
  var state = {schemaVersion: 1, adapter: 'macos-appkit', restoration: 'exact',
    scope: 'per_display', displays: [], sharedOptions: {}};
  var degraded = false;
  displays.forEach(function(item) {
    try {
      var url = workspace.desktopImageURLForScreen(item.screen);
      if (!url || url.isNil() || !url.isFileURL) {
        degraded = true;
        return;
      }
      var path = String(ObjC.unwrap(url.path));
      validImage(path);
      var opts = {};
      try {
        opts = encodedOptions(workspace.desktopImageOptionsForScreen(item.screen));
      } catch (optError) {
        degraded = true;
      }
      state.displays.push({id: item.id, imagePath: path, options: opts});
    } catch (screenError) {
      degraded = true;
    }
  });
  if (degraded || state.displays.length !== displays.length ||
      Number($(JSON.stringify(state)).lengthOfBytesUsingEncoding($.NSUTF8StringEncoding)) > snapshotLimit) {
    // Dynamic/aerial wallpapers, folders, or unknown Sonoma/Sequoia AppKit
    // options degrade restoration to image_only while preserving static screens.
    state.restoration = 'image_only';
    if (Number($(JSON.stringify(state)).lengthOfBytesUsingEncoding($.NSUTF8StringEncoding)) > snapshotLimit) {
      state.displays = [];
    }
  }
  return state;
}

function readDesktopState(path) {
  absolutePath(path, 'Desktop snapshot');
  var error = Ref();
  var attributes = $.NSFileManager.defaultManager.attributesOfItemAtPathError(path, error);
  if (!attributes || attributes.isNil() ||
      String(ObjC.unwrap(attributes.objectForKey($.NSFileType))) !== String(ObjC.unwrap($.NSFileTypeRegular)) ||
      (Number(ObjC.unwrap(attributes.objectForKey($.NSFilePosixPermissions))) & 0xfff) !== 0x180 ||
      Number(ObjC.unwrap(attributes.objectForKey($.NSFileSize))) > snapshotLimit) {
    throw new Error('Desktop snapshot must be a private 0600 regular file within the size limit');
  }
  var data = $.NSFileManager.defaultManager.contentsAtPath(path);
  if (!data || data.isNil() || Number(data.length) > snapshotLimit) throw new Error('Desktop snapshot is unreadable');
  var text = $.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding);
  if (!text || text.isNil()) throw new Error('Desktop snapshot must be UTF-8 JSON');
  return JSON.parse(String(ObjC.unwrap(text)));
}

function restoreDesktopState(path, displays) {
  var state = readDesktopState(path);
  var fields = ['schemaVersion', 'adapter', 'restoration', 'scope', 'displays', 'sharedOptions'];
  objectFields(state, fields, fields, 'desktop snapshot');
  if (state.schemaVersion !== 1 || state.adapter !== 'macos-appkit' ||
      state.restoration !== 'exact' || state.scope !== 'per_display') {
    throw new Error('Unsupported desktop snapshot schema or adapter');
  }
  objectFields(state.sharedOptions, [], [], 'shared options');
  if (!Array.isArray(state.displays) || state.displays.length === 0 || state.displays.length > 64) {
    throw new Error('Desktop snapshot must select 1 to 64 displays');
  }
  var seen = {};
  // Finish every schema, screen, image and color check before changing a screen.
  var jobs = state.displays.map(function(value) {
    objectFields(value, ['id', 'imagePath', 'options'], ['id', 'imagePath', 'options'], 'display');
    if (typeof value.id !== 'string' ||
        (!/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(value.id) &&
         !/^display-\d+$/.test(value.id)) ||
        seen[value.id]) {
      throw new Error('Invalid or duplicate snapshot display');
    }
    seen[value.id] = true;
    var display = displays.filter(function(item) { return item.id === value.id; })[0];
    if (!display) throw new Error('A snapshot display is no longer available');
    return {display: display, url: validImage(value.imagePath), options: decodedOptions(value.options)};
  });
  var workspace = $.NSWorkspace.sharedWorkspace;
  var completed = 0;
  var attempted = 0;
  var deadline = Date.now() + 8000;
  try {
    jobs.forEach(function(job) {
      var error = Ref();
      attempted++;
      if (!workspace.setDesktopImageURLForScreenOptionsError(job.url, job.display.screen, job.options, error)) {
        throw new Error('AppKit rejected display ' + job.display.id);
      }
      var equal = false;
      for (var attempt = 0; attempt < 30; attempt++) {
        var url = workspace.desktopImageURLForScreen(job.display.screen);
        var options = workspace.desktopImageOptionsForScreen(job.display.screen);
        equal = url && !url.isNil() && options && !options.isNil() &&
          String(ObjC.unwrap(url.URLByResolvingSymlinksInPath.path)) ===
            String(ObjC.unwrap(job.url.URLByResolvingSymlinksInPath.path)) &&
          options.isEqualToDictionary(job.options);
        if (equal || Date.now() >= deadline) break;
        $.NSThread.sleepForTimeInterval(0.1);
      }
      if (!equal) throw new Error('Desktop image or full AppKit options did not verify for ' + job.display.id);
      completed++;
    });
  } catch (error) {
    throw new Error('Desktop restore failed after attempting ' + attempted + ' and verifying ' + completed +
      ' of ' + jobs.length + ' displays: ' + error.message);
  }
  return null;
}

function dispatch(args) {
  var operation = args[0];
  var displays = screens();
  if (operation === 'probe') {
    return {adapter: 'macos-appkit', desktop: displays.length > 0,
      lockScreen: false, perDisplay: displays.length > 0,
      placements: ['fill', 'fit', 'stretch', 'center'],
      limitation: 'macOS has no separate public lock-screen wallpaper API.'};
  }
  if (operation === 'listDisplays') {
    return displays.map(function(item) {
      var frame = item.screen.frame;
      var scale = Number(item.screen.backingScaleFactor);
      return {id: item.id, legacyIds: [item.legacy],
        name: String(ObjC.unwrap(item.screen.localizedName)),
        width: Math.round(frame.size.width * scale),
        height: Math.round(frame.size.height * scale), scale: scale,
        isPrimary: frame.origin.x === 0 && frame.origin.y === 0};
    });
  }
  if (operation === 'currentDesktopWallpapers') {
    var wallpapers = {};
    displays.forEach(function(item) {
      var url = $.NSWorkspace.sharedWorkspace.desktopImageURLForScreen(item.screen);
      if (url && !url.isNil()) wallpapers[item.id] = String(ObjC.unwrap(url.path));
    });
    return wallpapers;
  }
  if (operation === 'currentDesktopState' && args.length === 1) return currentDesktopState(displays);
  if (operation === 'restoreDesktopState' && args.length === 2) return restoreDesktopState(args[1], displays);
  if (operation === 'currentLockScreenWallpaper') return null;
  if (operation !== 'setDesktop' || args.length !== 4) throw new Error('Unsupported driver operation or arguments');
  var image = args[1], placement = args[2], target = args[3];
  var url = validImage(image);
  if (['fill', 'fit', 'stretch', 'center'].indexOf(placement) === -1) throw new Error('Unsupported placement');
  var selected = displays.filter(function(item) { return !target || item.id === target || item.legacy === target; });
  if (selected.length === 0) throw new Error('The target display is no longer available');
  var options = $.NSMutableDictionary.alloc.init;
  options.setObjectForKey($(placement === 'stretch' ? 1 : placement === 'center' ? 2 : 3), $.NSWorkspaceDesktopImageScalingKey);
  options.setObjectForKey($(placement === 'fill'), $.NSWorkspaceDesktopImageAllowClippingKey);
  selected.forEach(function(item) {
    var error = Ref();
    if (!$.NSWorkspace.sharedWorkspace.setDesktopImageURLForScreenOptionsError(url, item.screen, options, error)) {
      throw new Error(error[0] ? String(ObjC.unwrap(error[0].localizedDescription)) : 'AppKit rejected the wallpaper');
    }
  });
  return null;
}

function run(args) {
  return JSON.stringify(dispatch(args));
}
