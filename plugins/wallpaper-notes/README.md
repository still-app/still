# Text formatter example

A developer utility example for Still's API 1.9 native UI contract. It formats
user-provided text with a heading, paragraph or compact-line layout, and an
optional footer. Drafts and formatted output stay in this plugin's configuration.

The descriptor demonstrates native fields, groups, conditional controls,
credential references and bounded Wasm actions. It declares setup and example
pages, with no contributions to host-page regions. Image-bound notes belong to
the local library's image data model; this example has no image binding.

## Build and try the example

From the repository root:

```sh
python scripts/package_plugins.py wallpaper-notes --output .tools/developer-plugin-packages
```

Manually install the resulting four-file package through the host's normal
plugin installation flow. Enter a heading and input text, choose a format and
run **Format text**. The Wasm action normalizes whitespace and returns an atomic
configuration patch for the formatted output. Enable the optional footer or
private-storage demonstration to exercise conditional requirements.

The host provides the same configuration, enable switch, page mounting and
action lifecycle used by other plugins. Disabling retains the draft, output and
saved credential references for re-enabling.

## Compatibility

The existing package ID `org.wallpaper.utility.wallpaper-notes`, configuration
schema version 1, configuration keys and page IDs remain stable. Version 0.2.1
keeps previously saved drafts and private values. Its descriptor removes the
former History contribution; formatted text is displayed on the example's own
pages. Installing or updating this example does not delete user configuration.

## Public contract demonstrated

`UiExtension` composes text, controlled icons, schema fields and switches,
buttons, HTTPS help links, and row/column/group containers. Conditions control
visibility, availability and required fields. The native host owns typography,
spacing, layout and keyboard/focus behavior.

**Format text** and **Clear preview** use declared pure `RunUiAction` intents.
The host validates configuration and returned patches, checks revisions and
verified module identity, then commits atomically. Cancellation, route changes,
updates and disabling use the host-owned action lifecycle.

The optional private value demonstrates opaque credential references. The host
stores the value separately; the formatter neither reads it nor contacts a
service. The example requires no network, filesystem, process, account or model
capability.
