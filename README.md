# playheavy

E2E testing library for macOS native apps. Automate and verify GUI interactions with a Playwright-like API.

## Features

- **Accessibility API** based — search and interact with standard macOS app UI elements
- **Inspector Protocol** — test AX-incompatible apps (games, custom renderers) via JSON-RPC 2.0 over TCP with custom method handlers, properties, and event subscriptions
- **Playwright-style API** — auto-wait, Locator pattern, expect assertions
- **Visual Regression** — pixel-level screenshot comparison with diff heatmaps
- **OCR** — Vision Framework text recognition and click-by-text
- **Python bindings** — ctypes FFI wrapper for the Zig library
- **pytest plugin** — fixtures + HTML trace reports

## Requirements

- macOS 13+
- Zig 0.15.2 (`nix develop` for automatic setup)
- Python 3.10+
- Accessibility permission (System Settings > Privacy & Security > Accessibility)
- Screen Recording permission (for screenshot features)

## Installation

```bash
# 1. Build the native library
zig build dylib

# 2. Install the Python package (dev mode)
cd python && pip install -e .
```

## Quick Start

### Python (Locator pattern — recommended)

```python
from playheavy import App

with App.launch("Calculator") as app:
    clear = app.locator(role="AXButton", title="Clear")
    result = app.locator(role="AXStaticText", title="Result")

    clear.click()
    app.click(role="AXButton", title="5")
    app.click(role="AXButton", title="+")
    app.click(role="AXButton", title="3")
    app.click(role="AXButton", title="=")

    result.expect_text("8")
```

### Python (direct calls)

```python
from playheavy import App

with App(pid=12345) as app:
    app.click(role="AXButton", title="OK")
    app.fill("Hello", role="AXTextField", title="Input")
    app.expect_text("Hello", role="AXStaticText", title="Output")
    app.assert_screenshot("after_input", threshold=0.99)
```

### pytest

```python
# conftest.py
import pytest
from playheavy import App

@pytest.fixture
def app():
    with App.launch("MyApp") as a:
        yield a

# test_my_app.py
def test_submit(app):
    input_field = app.locator(role="AXTextField", title="Input")
    submit = app.locator(role="AXButton", title="Submit")
    output = app.locator(role="AXStaticText", title="Output")

    input_field.fill("Hello")
    submit.click()
    output.expect_text("Hello")
    assert submit.is_enabled()
```

```bash
pytest test_my_app.py --ph-trace=/tmp/trace.html
```

### Inspector Protocol (custom apps / games)

```python
from playheavy import App

with App.connect(port=9274) as app:
    tiles = app.find_all(role="custom")
    assert len(tiles) == 3

    app.fill("Hello", eid=tiles[0]["eid"])

    app.subscribe("text_changed")
    event = app.read_event(timeout=5.0)
    assert event["event"] == "text_changed"

    png = app.screenshot()
```

### Zig

```zig
const playheavy = @import("playheavy");
const App = playheavy.app.App;

var app = try App.init(allocator, pid);
defer app.deinit();

try app.click(.{ .role = "AXButton", .title = "OK" });
try app.fill(.{ .role = "AXTextField" }, "Hello");
try app.expectText(.{ .role = "AXStaticText" }, "Hello");
```

## API Reference

### App

| Method | Description |
|--------|-------------|
| `App(pid=N)` | Connect to an app by PID |
| `App.launch(name)` | Launch an app and connect |
| `App.connect(port)` | Connect via Inspector protocol |
| `app.locator(...)` | Create a Locator |
| `app.click(...)` | Click an element (auto-wait) |
| `app.fill(value, ...)` | Type text (auto-wait) |
| `app.get_text(...)` | Get element text |
| `app.press(key, ...)` | Press a key |
| `app.hotkey(combo)` | Send a key combo (e.g. "Cmd+Shift+a") |
| `app.type_text(text)` | Type a string |
| `app.scroll(dx, dy)` | Scroll |
| `app.focus(...)` | Set focus |
| `app.raise_window()` | Bring window to front |

### Inspector Protocol (App.connect)

| Method | Description |
|--------|-------------|
| `app.health()` | Health check (ready state + element count + PID) |
| `app.wait_until_ready(timeout_ms)` | Wait until the app is ready |
| `app.list_elements()` | List all registered elements |
| `app.find(...)` | Find an element matching criteria |
| `app.find_all(...)` | Find all elements matching criteria |
| `app.fill(value, eid=N)` | Set text on an element (auto mode detection) |
| `app.type_text(text, eid=N)` | Type text (auto mode detection, optional eid) |
| `app.screenshot()` | Screenshot (PNG bytes, client-side capture) |
| `app.subscribe(event, eid?)` | Subscribe to events |
| `app.unsubscribe(event)` | Unsubscribe from events |
| `app.read_event(timeout)` | Read a push event |

Event types: `element_added`, `element_removed`, `text_changed`, `bounds_changed`, `property_changed`

### Locator

```python
loc = app.locator(role="AXButton", title="Submit")
```

| Method | Description |
|--------|-------------|
| `loc.click()` | Click |
| `loc.fill(value)` | Type text |
| `loc.get_text()` | Get text |
| `loc.is_enabled()` | Check if enabled |
| `loc.is_visible()` | Check if visible |
| `loc.is_focused()` | Check if focused |
| `loc.is_checked()` | Check if checked |
| `loc.focus()` | Set focus |
| `loc.expect_text(v)` | Wait for text match (auto-retry) |
| `loc.expect_title(v)` | Wait for title match (auto-retry) |
| `loc.expect_enabled()` | Wait until enabled (auto-retry) |

### Errors

| Exception | Description |
|-----------|-------------|
| `PlayheavyError` | Base class |
| `TimeoutError` | Timeout |
| `AssertionError` | Assertion failure |
| `ElementNotFoundError` | Element not found |
| `EventError` | CGEvent creation failure |
| `CaptureError` | Capture failure |
| `UnknownKeyError` | Unknown key name |

## Architecture

```
playheavy/
├── src/
│   ├── app.zig              # High-level App API (auto-wait)
│   ├── capi.zig             # C ABI exports
│   ├── query.zig            # Element search DSL
│   ├── ax/                  # Accessibility API layer
│   │   ├── element.zig      # AXUIElement wrapper
│   │   ├── bindings.zig     # macOS extern declarations
│   │   └── cf.zig           # CoreFoundation utilities
│   ├── screenshot.zig       # Screenshots
│   ├── image_compare.zig    # Visual regression
│   ├── ocr.zig              # Vision OCR
│   ├── keyboard.zig         # Keyboard events
│   ├── mouse.zig            # Mouse events
│   ├── wait.zig             # Wait strategies
│   ├── inspector.zig        # Inspector SDK (embed in target app)
│   ├── inspector_client.zig # Inspector client (test side)
│   └── protocol.zig         # Inspector JSON-RPC 2.0 protocol
└── python/
    └── playheavy/
        ├── __init__.py       # Python API
        ├── trace.py          # HTML report generation
        └── pytest_plugin.py  # pytest plugin
```

## Development

```bash
just build          # Build library + CLI
just test           # Unit tests
just dylib          # Build .dylib for Python
just fmt            # zig fmt
just test-showcase  # Showcase App E2E tests
just test-counter   # Counter App E2E tests (Inspector)
just clean          # Clean cache
```

## License

[MIT](LICENSE)
