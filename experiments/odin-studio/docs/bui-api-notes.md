# BUI kit C API — reference notes

Vendored BUI: `vendor/bui` pinned to tag `v0.6.0` (commit `88c27fd6`). The
local host-device and external-texture delta lives in `patches/bui`; see §10.
Sources: `kit/include/BUI_kit.h`, `kit/intern/*`, `examples/kit_hello.c`,
`examples/components_demo.py`, `docs/c-api.md`, `docs/components.md`.

All identifiers are copied from the source. The API is pre-1.0: pin the tag,
rebuild against its header, and check `BK_version()` at run time.

## 1. Minimal lifecycle

```c
BKNode *root = BK_node_new("column");
BK_set_num(root, "padding", 8);

BKNode *button = BK_node_new("button");
BK_set_str(button, "text", "Apply");
BK_node_add(root, button, -1);          /* -1 = append */

BKContext *ctx = BK_context_new(root);
BKHost host = {0};
host.emit = on_event;
BK_context_set_host(ctx, &host);        /* copies the struct */

BKWindow *win = BK_window_new(ctx, "Cap", 1100, 720);
BK_window_show(win);
BK_window_run();                        /* until every window closes */
BK_window_free(win);
BK_context_free(ctx);                   /* does not free nodes */
BK_node_free(root);                     /* frees the subtree */
```

Order: build tree → context → host → window. Free window before context,
context before nodes. `BK_node_new` returns NULL for an unknown type.

`BKWindow` drives input, layout, `BK_render` and presentation. A bare
`BKContext` host must call `BK_render(ctx, raster, w, h, full)` itself when
`request` fires.

## 2. `BKHost`

```c
typedef struct BKHost {
  void *data;
  void (*request)(void *data);
  void (*set_cursor)(void *data, int cursor);
  void (*warp)(void *data, int x, int y);
  char *(*clipboard_get)(void *data);              /* malloc'd UTF-8 */
  void (*clipboard_set)(void *data, const char *text);
  void (*schedule)(void *data, int ms, int timer);
  void (*emit)(void *data, BKNode *node, int kind, void *ref, double a, double b);
} BKHost;
```

- `emit`: `node` is the emitting node (NULL for `BK_bind` hotkeys);
  `kind` is a `BK_EV_*`; `ref` is a menu item / bound / tree item ref;
  `a`, `b` are kind-specific numbers.
- `schedule(data, ms, timer)`: the host must call `BK_timer(ctx, timer)` on the
  UI thread later. `BK_TIMER_CUSTOM` is `-1` and must be forwarded unchanged.
- The native window replaces the whole host; only `emit` is forwarded from the
  previous host. Do not keep app state in `BKHost.data`.

`BKWindowCallbacks`:

```c
typedef struct BKWindowCallbacks {
  void *data;
  void (*on_timer)(void *data, BKWindow *win, int id);
  int  (*on_close)(void *data, BKWindow *win);   /* 0 keeps it open */
  void (*on_frame)(void *data, BKWindow *win);
  void (*on_focus)(void *data, BKWindow *win, int active);
} BKWindowCallbacks;
```

## 3. Events

```
BK_EV_CHANGE       value/index changed (a = value or index)
BK_EV_CLICK        button pressed
BK_EV_CALL         menu item / hotkey (ref)
BK_EV_RENAME       list/tree rename (a = row)
BK_EV_ACTIVATE     grid double-click / Return
BK_EV_TOGGLE       tree toggle (a = column, b = value)
BK_EV_BROWSE       path field browse
BK_EV_PRESS/RELEASE/DOUBLE/MOTION/ENTER/LEAVE  raw events
BK_EV_KEY          ref = "text\tkeysym", a = mods
BK_EV_WHEEL        a = delta
BK_EV_SUBMIT       text field Return
BK_EV_VIEW         view scrolled
BK_EV_SCROLL       a = 0/1/2, b = fraction/count
BK_EV_CONFIGURE    a = width, b = height
BK_EV_KEYRELEASE   ref = "\tkeysym", a = mods
```

Modifiers: `BK_SHIFT=1`, `BK_CTRL=2`, `BK_ALT=4`, `BK_BUTTON1=8`,
`BK_BUTTON2=16`, `BK_BUTTON3=32`, `BK_FROM_TOUCH=64`.

## 4. Node types and keys

Types: `column row split grid box panel tabs sidetabs sidebar nodeeditor
graphnode areaheader scroll scrollbar label separator progress button toggle
checkbox decorator text search hotkey number slider dropdown enum swatch
popover menubutton menubar list tree gridview ramp curve normal histogram frame
radio canvas textarea image meter custom video filebrowser`.

Common properties: `visible enabled align emboss vertical icon_only collapsed
integer live alpha square directory line bold events nopropagate viewevents
noscrollbar opaque html bare active_default`; numbers `value set_value default
min max step precision weight fill factor spacing padding columns rows tile
height split scroll scroll_x selmode text_color font_scale cursor current icon`;
strings `text title value set_value label description placeholder mask suffix
category icon icon_on text_align`; colors `color value bg text_color
set_value`; lists `items groups icons headers`.

| widget | type | label/text | value | layout | event |
|---|---|---|---|---|---|
| column | `column` | — | — | `padding`, `spacing`, `align` | — |
| row | `row` | — | — | `padding`, `spacing`; child `weight` | — |
| box | `box` | — | — | column layout + backdrop | — |
| panel | `panel` | `text`, `icon` | `collapsed` (flag), `value` mirrors open | body = `BK_node_child(panel, 0)` | `CHANGE` a=open |
| label | `label` | `text` | — | `icon`, `text_align`, `bold` | — |
| button | `button` | `text` | — | `icon`, `emboss` | `CLICK` |
| toggle | `toggle` | `label` | `value` 0/1 | `icon`, `icon_on` | `CHANGE` a=value |
| checkbox | `checkbox` | `label` | `value` 0/1 | — | `CHANGE` a=value |
| number | `number` | `label` | `value` | `min max step precision suffix integer` | `CHANGE` a=value |
| slider | `slider` | `label` | `value` | `min max step precision suffix integer` | `CHANGE` a=value |
| dropdown | `dropdown` | `label` | `value` = item index | `items`, `icons` | `CHANGE` a=index |
| enum | `enum` | `label` | `value` = segment | `items`, `vertical`, `icon_only` | `CHANGE` a=index |
| text | `text` | `label` | `value` / `text` | `placeholder`, `icon`, `live`, `mask` | `CHANGE` |
| search | `search` | `label` | `value` | `placeholder` | `CHANGE` |
| separator | `separator` | — | — | `factor`, `line`; `weight>0` spacer | — |
| scroll | `scroll` | — | `scroll` | one child, `height`/`rows` | — |
| tabs | `tabs` | `items` | `value`/`current` index | children = pages | `CHANGE` a=index |
| progress | `progress` | `text` | `factor` 0..1 | — | — |
| list | `list` | `items` | `value` = row | `rows`, `headers`, `icons` | `CHANGE` a=row |

Important:
- `column`/`row`/`grid`/`box` are stacks; geometry managers only apply to
  children of a `frame`.
- Column spare height goes to children with `fill`; row width is shared by
  `weight`.
- `button`/`label`/`panel`/`progress` use `text`; form widgets use `label`.
- `value` is silent; `set_value` also emits `BK_EV_CHANGE`.
- `BK_node_child(panel, 0)` is the panel body; children added to the panel are
  header widgets.
- Unknown property keys fail silently (setters return 0).

## 5. Values and lists

```c
int    BK_set_num(BKNode *, const char *key, double);
int    BK_set_str(BKNode *, const char *key, const char *);
int    BK_set_strs(BKNode *, const char *key, const char *const *, int n);
double BK_get_num(BKNode *, const char *key);
const char *BK_get_str(BKNode *, const char *key);
```

All setters copy strings. `BK_get_str` is borrowed and invalidated by the next
change. Populate dropdowns/lists with `BK_set_strs(node, "items", ...)` and
select with `BK_set_num(node, "value", index)`.

## 6. Theme, fonts, scale

```c
int  BK_set_theme(const char *name);   /* "dark" | "light" */
const char *BK_theme_name(void);
void BK_set_font(const char *family);
void BK_set_font_size(float points);
void BK_set_scale(float scale);
float BK_scale(void);
int  BK_unit(void);
void BK_set_animations(int enabled);
```

## 7. Threading, timers, frames

- Nodes, context, input, theme, images and windows are UI-thread only
  (macOS: main thread).
- `BKHost.schedule` → `BK_timer(ctx, timer)`; `-1` is reserved.
- `BK_window_timer(win, ms)` is one-shot; cancel with
  `BK_window_cancel_timer(win, id)`.
- `BK_window_request_frame(win, vsync)` runs `on_frame` then renders.
- Keep requesting while `BK_animating(ctx)` is non-zero.
- Damage rendering: `BK_render` returns redrawn regions; 0 means nothing
  changed.

## 8. Annotated example

```c
static void on_event(void *data, BKNode *node, int kind, void *ref,
                     double a, double b) {
  if (kind == BK_EV_CLICK)
    printf("clicked %s\n", BK_get_str(node, "text"));
  else if (kind == BK_EV_CHANGE)
    printf("%s = %g\n", BK_node_type(node), BK_get_num(node, "value"));
}

int main(void) {
  BKNode *root = BK_node_new("column");
  BK_set_num(root, "padding", 8);
  BK_set_num(root, "spacing", 6);

  BKNode *title = BK_node_new("label");
  BK_set_str(title, "text", "BUI from Odin");
  BK_node_add(root, title, -1);

  BKNode *size = BK_node_new("slider");
  BK_set_str(size, "label", "Size");
  BK_set_num(size, "min", 0);
  BK_set_num(size, "max", 10);
  BK_set_num(size, "value", 2.5);
  BK_node_add(root, size, -1);

  BKNode *apply = BK_node_new("button");
  BK_set_str(apply, "text", "Apply");
  BK_node_add(root, apply, -1);

  BKContext *ctx = BK_context_new(root);
  BKHost host = {0};
  host.emit = on_event;
  BK_context_set_host(ctx, &host);

  BKWindow *win = BK_window_new(ctx, "BUI from C", 320, 200);
  BK_window_show(win);
  BK_window_run();
  BK_window_free(win);
  BK_context_free(ctx);
  BK_node_free(root);
}
```

## 9. Gotchas for a foreign binding

1. Handles are opaque; structs (`BKHost`, `BKWindowCallbacks`, `BKMenuSpec`,
   …) can gain fields before 1.0. Pass pointers from the language, never copy
   by value into C.
2. Setters copy strings; getters borrow. `"display"` uses a static buffer.
3. `BK_node_set_ref` does not retain; `BK_node_add` retains child refs and the
   parent then does not free those children. Avoid refs unless needed.
4. `BK_window_new` replaces the host; only `emit` is forwarded.
5. `-1` timer id is reserved.
6. Unknown keys are silent — check setter return codes.
7. `value` is a number for numeric widgets and a string for text widgets;
   `set_value` notifies, `value` does not.
8. Panel content lives in `BK_node_child(panel, 0)`.
9. On Windows, DPI changes call `BK_set_scale` globally.
10. Pin the release tag; the C API may change in any pre-1.0 release.

## 10. GPU host textures (patched)

The tracked patch in `patches/bui` adds a Direct3D 11 host path:

- `BUI_gpu_set_device(device, context)` before the first raster makes BUI draw
  on the host's `ID3D11Device` and immediate context. The host keeps its
  reference; BUI adds its own.
- `BUI_raster_gpu_device(raster)` returns the device a host texture must be
  created on (NULL on GL).
- `BUI_PIXMAP_TEXTURE` is a `BuiPixmap` format: `px` is an
  `ID3D11Texture2D*` created on that device, `key` is nonzero and names the
  texture (a new key when it is recreated), and `stream` is 0. The texture is
  sampled in place; BUI holds a reference while it is registered. Call
  `BUI_image_forget(key)` when the host destroys it.
- The output texture needs `D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE`
  for a `VideoProcessorBlt`, and must be `B8G8R8A8_UNORM`; the decoder's
  `B8G8R8X8_UNORM` sample satisfies the same sampling path.
- One device and one immediate context means no keyed mutex: commands are
  ordered on the context. The host device must already be
  `ID3D10Multithread::SetMultithreadProtected(TRUE)` when two threads use it.
- GL keeps the symbols but has no host textures; `BUI_PIXMAP_TEXTURE` draws
  nothing there.
