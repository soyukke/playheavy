"""playheavy — macOS ネイティブアプリ E2E テストライブラリ (Python バインディング)

Usage:

    ## Accessibility API モード（標準アプリ）
    from playheavy import App, Locator

    with App(pid=12345) as app:
        # Locator パターン (推奨)
        btn = app.locator(role="AXButton", title="OK")
        btn.click()
        btn.expect_text("Done")

        # 直接呼び出し (従来互換)
        app.click(text="OK")
        app.fill("テスト", role="AXTextField")
        app.assert_screenshot("after_click")

    ## Inspector プロトコルモード（カスタムアプリ・ゲーム）
    with App.connect(port=9274) as app:
        app.wait_until_ready(timeout_ms=10000)   # 初期化完了まで待機
        elements = app.list_elements()           # 全要素取得
        tiles = app.find_all(role="custom")       # 複数要素検索
        app.fill("Hello", eid=3)                  # テキスト設定 (eid 指定)
        app.type_text("hello", eid=3)             # テキスト入力 (eid 指定)
        app.subscribe("text_changed", eid=3)      # イベント購読
        event = app.read_event(timeout=5.0)       # push イベント読み取り
        png_bytes = app.screenshot()              # スクリーンショット
"""

import ctypes
import ctypes.util
import json
import os
import socket
import subprocess


# ================================================================
# エラー型
# ================================================================


class PlayheavyError(Exception):
    """playheavy の操作エラー (基底クラス)。"""

    pass


class TimeoutError(PlayheavyError):
    """タイムアウト: 要素が指定時間内に見つからなかった。"""

    pass


class AssertionError(PlayheavyError):
    """アサーション失敗 (スクリーンショット比較、expect 等)。"""

    pass


class EventError(PlayheavyError):
    """CGEvent の生成に失敗。"""

    pass


class ElementNotFoundError(PlayheavyError):
    """UI 要素が見つからない、または無効。"""

    pass


class CaptureError(PlayheavyError):
    """スクリーンショットのキャプチャに失敗。"""

    pass


class UnknownKeyError(PlayheavyError):
    """不明なキー名。"""

    pass


_ERROR_MAP: dict[int, type[PlayheavyError]] = {
    -1: TimeoutError,
    -2: AssertionError,
    -3: EventError,
    -4: ElementNotFoundError,
    -5: CaptureError,
    -6: PlayheavyError,
    -7: UnknownKeyError,
}


# ================================================================
# ネイティブライブラリのロード
# ================================================================


def _find_lib() -> str:
    """libplayheavy_c.dylib を検索する。"""
    # 1. 環境変数
    env_path = os.environ.get("PLAYHEAVY_LIB")
    if env_path and os.path.exists(env_path):
        return env_path

    # 2. パッケージ同梱 (pip install 時)
    pkg_dir = os.path.dirname(os.path.abspath(__file__))
    local = os.path.join(pkg_dir, "libplayheavy_c.dylib")
    if os.path.exists(local):
        return local

    # 3. zig-out (開発時)
    project_root = os.path.dirname(os.path.dirname(pkg_dir))
    zig_out = os.path.join(project_root, "zig-out", "lib", "libplayheavy_c.dylib")
    if os.path.exists(zig_out):
        return zig_out

    raise FileNotFoundError(
        "libplayheavy_c.dylib が見つかりません。\n"
        "'zig build dylib' でビルドするか、PLAYHEAVY_LIB 環境変数を設定してください。"
    )


_lib = ctypes.cdll.LoadLibrary(_find_lib())

# --- C API シグネチャ定義 ---

_lib.ph_app_create.restype = ctypes.c_void_p
_lib.ph_app_create.argtypes = [ctypes.c_int]

_lib.ph_app_connect.restype = ctypes.c_void_p
_lib.ph_app_connect.argtypes = [ctypes.c_uint16]

_lib.ph_app_destroy.restype = None
_lib.ph_app_destroy.argtypes = [ctypes.c_void_p]

_lib.ph_click.restype = ctypes.c_int
_lib.ph_click.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]

_lib.ph_click_desc.restype = ctypes.c_int
_lib.ph_click_desc.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]

_lib.ph_click_by_text.restype = ctypes.c_int
_lib.ph_click_by_text.argtypes = [ctypes.c_void_p, ctypes.c_char_p]

_lib.ph_fill.restype = ctypes.c_int
_lib.ph_fill.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p]

_lib.ph_get_text.restype = ctypes.c_int
_lib.ph_get_text.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t]

_lib.ph_screenshot_pid.restype = ctypes.c_int
_lib.ph_screenshot_pid.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_size_t]

_lib.ph_assert_screenshot.restype = ctypes.c_int
_lib.ph_assert_screenshot.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_double]

_lib.ph_wait_for_text.restype = ctypes.c_int
_lib.ph_wait_for_text.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint64]

_lib.ph_wait_for_stable.restype = ctypes.c_int
_lib.ph_wait_for_stable.argtypes = [ctypes.c_void_p, ctypes.c_uint64]

_lib.ph_set_timeout.restype = None
_lib.ph_set_timeout.argtypes = [ctypes.c_void_p, ctypes.c_uint64]

_lib.ph_last_error.restype = ctypes.c_char_p
_lib.ph_last_error.argtypes = [ctypes.c_void_p]

# --- 新規 C API シグネチャ ---

_lib.ph_app_launch.restype = ctypes.c_void_p
_lib.ph_app_launch.argtypes = [ctypes.c_char_p]

_lib.ph_app_terminate.restype = ctypes.c_int
_lib.ph_app_terminate.argtypes = [ctypes.c_void_p]

_lib.ph_press.restype = ctypes.c_int
_lib.ph_press.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]

_lib.ph_hotkey.restype = ctypes.c_int
_lib.ph_hotkey.argtypes = [ctypes.c_void_p, ctypes.c_char_p]

_lib.ph_type_text.restype = ctypes.c_int
_lib.ph_type_text.argtypes = [ctypes.c_void_p, ctypes.c_char_p]

_lib.ph_scroll.restype = ctypes.c_int
_lib.ph_scroll.argtypes = [ctypes.c_void_p, ctypes.c_int32, ctypes.c_int32]

_lib.ph_is_enabled.restype = ctypes.c_int
_lib.ph_is_enabled.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]

_lib.ph_is_focused.restype = ctypes.c_int
_lib.ph_is_focused.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]

_lib.ph_is_visible.restype = ctypes.c_int
_lib.ph_is_visible.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]

_lib.ph_is_checked.restype = ctypes.c_int
_lib.ph_is_checked.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]

_lib.ph_expect_text.restype = ctypes.c_int
_lib.ph_expect_text.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint64]

_lib.ph_expect_title.restype = ctypes.c_int
_lib.ph_expect_title.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint64]

_lib.ph_expect_enabled.restype = ctypes.c_int
_lib.ph_expect_enabled.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint64]

_lib.ph_focus.restype = ctypes.c_int
_lib.ph_focus.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]

_lib.ph_raise_window.restype = ctypes.c_int
_lib.ph_raise_window.argtypes = [ctypes.c_void_p]


# ================================================================
# Locator
# ================================================================


class Locator:
    """Playwright 風の遅延セレクタ。

    要素を再利用可能な形で参照する。アクション呼び出し時に auto-wait で要素を検索する。

    Usage:
        submit = app.locator(role="AXButton", title="Submit")
        submit.click()
        assert submit.is_enabled()
        submit.expect_text("OK")
    """

    def __init__(
        self,
        app: "App",
        *,
        role: str | None = None,
        title: str | None = None,
        description: str | None = None,
        text: str | None = None,
        name: str | None = None,
    ):
        self._app = app
        self._role = role
        self._title = title
        self._description = description
        self._text = text
        self._name = name

    def __repr__(self) -> str:
        parts = []
        if self._role:
            parts.append(f'role="{self._role}"')
        if self._title:
            parts.append(f'title="{self._title}"')
        if self._description:
            parts.append(f'description="{self._description}"')
        if self._text:
            parts.append(f'text="{self._text}"')
        if self._name:
            parts.append(f'name="{self._name}"')
        return f'Locator({", ".join(parts)})'

    # ---- アクション ----

    def click(self):
        """要素をクリックする (auto-wait)。"""
        self._app.click(
            role=self._role,
            title=self._title,
            description=self._description,
            text=self._text,
            name=self._name,
        )

    def fill(self, value: str):
        """テキストフィールドに値を入力する (auto-wait)。"""
        self._app.fill(value, role=self._role, title=self._title)

    def focus(self):
        """要素にフォーカスを設定する。"""
        self._app.focus(role=self._role, title=self._title)

    # ---- 取得 ----

    def get_text(self) -> str:
        """要素のテキスト (AXValue) を取得する。"""
        return self._app.get_text(role=self._role, title=self._title, name=self._name)

    # ---- 状態 ----

    def is_enabled(self) -> bool:
        """要素が有効かどうかを返す。"""
        return self._app.is_enabled(role=self._role, title=self._title)

    def is_focused(self) -> bool:
        """要素がフォーカスを持っているかどうかを返す。"""
        return self._app.is_focused(role=self._role, title=self._title)

    def is_visible(self) -> bool:
        """要素が可視かどうかを返す。"""
        return self._app.is_visible(role=self._role, title=self._title)

    def is_checked(self) -> bool:
        """チェックボックスがチェック状態かどうかを返す。"""
        return self._app.is_checked(role=self._role, title=self._title)

    # ---- リトライ付きアサーション ----

    def expect_text(self, expected: str, *, timeout_ms: int = 0):
        """要素のテキストが期待値になるまで待機する (auto-retry)。"""
        self._app.expect_text(
            expected, role=self._role, title=self._title, timeout_ms=timeout_ms
        )

    def expect_title(self, expected: str, *, timeout_ms: int = 0):
        """要素のタイトルが期待値になるまで待機する (auto-retry)。"""
        self._app.expect_title(
            expected, role=self._role, title=self._title, timeout_ms=timeout_ms
        )

    def expect_enabled(self, *, timeout_ms: int = 0):
        """要素が有効になるまで待機する (auto-retry)。"""
        self._app.expect_enabled(
            role=self._role, title=self._title, timeout_ms=timeout_ms
        )


# ================================================================
# App
# ================================================================


def _selector_str(
    role: str | None = None,
    title: str | None = None,
    description: str | None = None,
    text: str | None = None,
    name: str | None = None,
) -> str:
    """セレクタをデバッグ用文字列にフォーマットする。"""
    parts = []
    if role:
        parts.append(f'role="{role}"')
    if title:
        parts.append(f'title="{title}"')
    if description:
        parts.append(f'description="{description}"')
    if text:
        parts.append(f'text="{text}"')
    if name:
        parts.append(f'name="{name}"')
    return ", ".join(parts) if parts else "(no selector)"


class App:
    """macOS ネイティブアプリの E2E テストハンドル。

    Usage:
        with App(pid=12345) as app:
            app.click(text="スタート")
            app.assert_screenshot("main_menu")

        # Locator パターン
        with App.launch("Calculator") as app:
            btn = app.locator(role="AXButton", title="=")
            btn.click()
    """

    def __init__(self, pid: int, *, timeout_ms: int = 5000):
        self._handle = _lib.ph_app_create(pid)
        self._mode = "ax"
        if not self._handle:
            raise PlayheavyError(f"アプリに接続できません (pid={pid})")
        if timeout_ms != 5000:
            _lib.ph_set_timeout(self._handle, timeout_ms)

    @property
    def _is_inspector(self) -> bool:
        return self._mode == "inspector"

    @staticmethod
    def from_name(name: str, **kwargs) -> "App":
        """プロセス名から App を作成する。"""
        try:
            output = subprocess.check_output(["pgrep", name], text=True).strip()
            pid = int(output.splitlines()[0])
        except (subprocess.CalledProcessError, ValueError, IndexError):
            raise PlayheavyError(f"プロセス '{name}' が見つかりません")
        return App(pid=pid, **kwargs)

    @staticmethod
    def connect(port: int = 9274, **kwargs) -> "App":
        """Inspector プロトコルで接続する (ゲーム等 AX 非対応アプリ用)。"""
        app = object.__new__(App)
        app._handle = None
        app._sock = socket.create_connection(("127.0.0.1", port))
        app._rfile = app._sock.makefile("rb")
        app._next_id = 1
        app._mode = "inspector"
        app._inspector_pid: int | None = None
        app._pending_events: list[dict] = []
        return app

    def _check(self, rc: int, context: str = ""):
        """C API の戻り値をチェックし、エラー時は適切な例外を送出する。"""
        if rc < 0:
            msg = _lib.ph_last_error(self._handle)
            detail = msg.decode() if msg else f"error code {rc}"
            if context:
                detail = f"{context}: {detail}"
            exc_cls = _ERROR_MAP.get(rc, PlayheavyError)
            raise exc_cls(detail)

    # ================================================================
    # Locator ファクトリ
    # ================================================================

    def locator(
        self,
        *,
        role: str | None = None,
        title: str | None = None,
        description: str | None = None,
        text: str | None = None,
        name: str | None = None,
    ) -> Locator:
        """要素の Locator を作成する。Locator は再利用・チェインが可能。

        Usage:
            submit = app.locator(role="AXButton", title="Submit")
            submit.click()
            assert submit.is_enabled()
        """
        return Locator(
            self,
            role=role,
            title=title,
            description=description,
            text=text,
            name=name,
        )

    # ================================================================
    # 操作
    # ================================================================

    def click(
        self,
        *,
        role: str | None = None,
        title: str | None = None,
        description: str | None = None,
        text: str | None = None,
        name: str | None = None,
    ):
        """要素をクリックする。Inspector モードでは name/role で検索。"""
        if self._is_inspector:
            search_name = name or title or text
            if not search_name and not role:
                raise PlayheavyError("name, title, text, role のいずれかを指定してください")
            resp = self._send("find", **({"name": search_name} if search_name else {"role": role}))
            eid = resp["eid"]
            resp = self._send("click", eid=eid)
            return
        ctx = _selector_str(role=role, title=title, description=description, text=text, name=name)
        if text is not None:
            self._check(_lib.ph_click_by_text(self._handle, text.encode()), f"click({ctx})")
        elif description is not None:
            self._check(
                _lib.ph_click_desc(
                    self._handle,
                    role.encode() if role else None,
                    description.encode(),
                ),
                f"click({ctx})",
            )
        else:
            self._check(
                _lib.ph_click(
                    self._handle,
                    role.encode() if role else None,
                    (title or name or "").encode() if (title or name) else None,
                ),
                f"click({ctx})",
            )

    def fill(
        self, value: str, *, eid: int | None = None, role: str | None = None, title: str | None = None, name: str | None = None
    ):
        """テキストフィールドに値を入力する (auto-wait)。

        Inspector モードでは eid 指定またはロール/名前で検索して fill する。
        """
        if self._is_inspector:
            if eid is None:
                search_name = name or title
                resp = self._send("find", **({"name": search_name} if search_name else {"role": role}))
                eid = resp["eid"]
            self._send("fill", eid=eid, value=value)
            return
        ctx = _selector_str(role=role, title=title)
        self._check(
            _lib.ph_fill(
                self._handle,
                role.encode() if role else None,
                title.encode() if title else None,
                value.encode(),
            ),
            f"fill({ctx}, value=\"{value}\")",
        )

    def get_text(self, *, role: str | None = None, title: str | None = None, name: str | None = None) -> str:
        """要素のテキストを取得する。Inspector モードではプロトコル経由。"""
        if self._is_inspector:
            search_name = name or title
            if not search_name and not role:
                raise PlayheavyError("name, title, role のいずれかを指定してください")
            resp = self._send("find", **({"name": search_name} if search_name else {"role": role}))
            eid = resp["eid"]
            resp = self._send("get_text", eid=eid)
            return resp.get("text", "")
        ctx = _selector_str(role=role, title=title, name=name)
        buf = (ctypes.c_char * 4096)()
        rc = _lib.ph_get_text(
            self._handle,
            role.encode() if role else None,
            (title or name or "").encode() if (title or name) else None,
            buf,
            ctypes.c_size_t(4096),
        )
        if rc < 0:
            msg = _lib.ph_last_error(self._handle)
            detail = msg.decode() if msg else f"error code {rc}"
            exc_cls = _ERROR_MAP.get(rc, PlayheavyError)
            raise exc_cls(f"get_text({ctx}): {detail}")
        return buf.value.decode()

    def assert_screenshot(self, name: str, threshold: float = 0.99):
        """スクリーンショットをベースラインと比較する。"""
        self._check(
            _lib.ph_assert_screenshot(self._handle, name.encode(), threshold),
            f'assert_screenshot(name="{name}", threshold={threshold})',
        )

    def wait_for_text(self, text: str, timeout_ms: int = 0):
        """OCR テキストが画面に現れるまで待機する。"""
        self._check(
            _lib.ph_wait_for_text(self._handle, text.encode(), timeout_ms),
            f'wait_for_text("{text}")',
        )

    def wait_for_stable(self, timeout_ms: int = 0):
        """画面が安定するまで待機する。"""
        self._check(
            _lib.ph_wait_for_stable(self._handle, timeout_ms),
            "wait_for_stable",
        )

    def set_timeout(self, timeout_ms: int):
        """デフォルトタイムアウト (ms) を変更する。"""
        _lib.ph_set_timeout(self._handle, timeout_ms)

    # ================================================================
    # アプリ起動・終了
    # ================================================================

    @staticmethod
    def launch(name: str, *, timeout_ms: int = 5000) -> "App":
        """アプリを起動して App を返す。例: App.launch("Calculator")"""
        handle = _lib.ph_app_launch(name.encode())
        if not handle:
            raise PlayheavyError(f"アプリ '{name}' を起動できません")
        app = object.__new__(App)
        app._handle = handle
        app._mode = "ax"
        if timeout_ms != 5000:
            _lib.ph_set_timeout(app._handle, timeout_ms)
        return app

    def terminate(self):
        """アプリを終了する (SIGTERM)。"""
        self._check(_lib.ph_app_terminate(self._handle), "terminate")

    # ================================================================
    # フォーカス・ウィンドウ
    # ================================================================

    def focus(self, *, role: str | None = None, title: str | None = None):
        """要素にフォーカスを設定する (AXFocused = true)。"""
        ctx = _selector_str(role=role, title=title)
        self._check(_lib.ph_focus(
            self._handle,
            role.encode() if role else None,
            title.encode() if title else None,
        ), f"focus({ctx})")

    def raise_window(self):
        """ウィンドウを前面に出す。"""
        self._check(_lib.ph_raise_window(self._handle), "raise_window")

    # ================================================================
    # キーボード
    # ================================================================

    def press(self, key: str, *, shift: bool = False, ctrl: bool = False,
              alt: bool = False, cmd: bool = False):
        """キーを押す。例: app.press("Enter"), app.press("c", cmd=True)"""
        flags = (int(shift) << 0) | (int(ctrl) << 1) | (int(alt) << 2) | (int(cmd) << 3)
        mods = []
        if cmd:
            mods.append("Cmd")
        if ctrl:
            mods.append("Ctrl")
        if alt:
            mods.append("Alt")
        if shift:
            mods.append("Shift")
        mod_str = "+".join(mods) + "+" if mods else ""
        self._check(
            _lib.ph_press(self._handle, key.encode(), flags),
            f'press("{mod_str}{key}")',
        )

    def hotkey(self, combo: str):
        """複合キーを1回で送信する。例: app.hotkey("Cmd+Shift+a"), app.hotkey("Ctrl+c")"""
        self._check(
            _lib.ph_hotkey(self._handle, combo.encode()),
            f'hotkey("{combo}")',
        )

    def type_text(self, text: str, *, eid: int | None = None):
        """文字列をタイプする。

        Inspector モードでは Inspector プロトコル経由で入力。eid 指定可。
        AX モードでは 1 文字ずつキーイベント送信。
        """
        if self._is_inspector:
            params: dict = {"text": text}
            if eid is not None:
                params["eid"] = eid
            self._send("type_text", **params)
            return
        self._check(
            _lib.ph_type_text(self._handle, text.encode()),
            f'type_text("{text}")',
        )

    # ================================================================
    # スクロール
    # ================================================================

    def scroll(self, delta_x: int = 0, delta_y: int = 0):
        """スクロールする。delta_y > 0 は上方向。"""
        self._check(
            _lib.ph_scroll(self._handle, delta_x, delta_y),
            f"scroll(dx={delta_x}, dy={delta_y})",
        )

    # ================================================================
    # 要素状態
    # ================================================================

    def is_enabled(self, *, role: str | None = None, title: str | None = None) -> bool:
        """要素が有効かどうかを返す。"""
        ctx = _selector_str(role=role, title=title)
        rc = _lib.ph_is_enabled(
            self._handle,
            role.encode() if role else None,
            title.encode() if title else None,
        )
        if rc < 0:
            self._check(rc, f"is_enabled({ctx})")
        return rc == 1

    def is_focused(self, *, role: str | None = None, title: str | None = None) -> bool:
        """要素がフォーカスを持っているかどうかを返す。"""
        ctx = _selector_str(role=role, title=title)
        rc = _lib.ph_is_focused(
            self._handle,
            role.encode() if role else None,
            title.encode() if title else None,
        )
        if rc < 0:
            self._check(rc, f"is_focused({ctx})")
        return rc == 1

    def is_visible(self, *, role: str | None = None, title: str | None = None) -> bool:
        """要素が可視かどうかを返す。"""
        ctx = _selector_str(role=role, title=title)
        rc = _lib.ph_is_visible(
            self._handle,
            role.encode() if role else None,
            title.encode() if title else None,
        )
        if rc < 0:
            self._check(rc, f"is_visible({ctx})")
        return rc == 1

    def is_checked(self, *, role: str | None = None, title: str | None = None) -> bool:
        """チェックボックスがチェック状態かどうかを返す。"""
        ctx = _selector_str(role=role, title=title)
        rc = _lib.ph_is_checked(
            self._handle,
            role.encode() if role else None,
            title.encode() if title else None,
        )
        if rc < 0:
            self._check(rc, f"is_checked({ctx})")
        return rc == 1

    # ================================================================
    # リトライ付きアサーション
    # ================================================================

    def expect_text(self, expected: str, *, role: str | None = None,
                    title: str | None = None, timeout_ms: int = 0):
        """要素のテキストが期待値になるまで待機する (auto-retry)。"""
        ctx = _selector_str(role=role, title=title)
        self._check(_lib.ph_expect_text(
            self._handle,
            role.encode() if role else None,
            title.encode() if title else None,
            expected.encode(),
            timeout_ms,
        ), f'expect_text({ctx}, expected="{expected}")')

    def expect_title(self, expected: str, *, role: str | None = None,
                     title: str | None = None, timeout_ms: int = 0):
        """要素のタイトルが期待値になるまで待機する (auto-retry)。"""
        ctx = _selector_str(role=role, title=title)
        self._check(_lib.ph_expect_title(
            self._handle,
            role.encode() if role else None,
            title.encode() if title else None,
            expected.encode(),
            timeout_ms,
        ), f'expect_title({ctx}, expected="{expected}")')

    def expect_enabled(self, *, role: str | None = None,
                       title: str | None = None, timeout_ms: int = 0):
        """要素が有効 (enabled) になるまで待機する (auto-retry)。"""
        ctx = _selector_str(role=role, title=title)
        self._check(_lib.ph_expect_enabled(
            self._handle,
            role.encode() if role else None,
            title.encode() if title else None,
            timeout_ms,
        ), f"expect_enabled({ctx})")

    # ================================================================
    # Inspector プロトコル専用メソッド
    # ================================================================

    def _decode_event_notification(self, msg: dict) -> dict | None:
        """JSON-RPC Notification を playheavy のイベント辞書に変換する。"""
        event_method = msg.get("method", "")
        if isinstance(event_method, str) and event_method.startswith("event.") and "id" not in msg:
            raw_params = msg.get("params", {})
            params = dict(raw_params) if isinstance(raw_params, dict) else {"params": raw_params}
            params["event"] = event_method[6:]
            return params
        return None

    def _read_message(self) -> dict | None:
        line = self._rfile.readline().decode()
        if not line:
            return None
        return json.loads(line)

    def _send(self, method: str, **params) -> dict:
        """Inspector に JSON-RPC 2.0 リクエストを送信し、result を返す。"""
        request_id = self._next_id
        msg: dict = {"jsonrpc": "2.0", "method": method, "id": request_id}
        if params:
            msg["params"] = params
        self._next_id += 1
        self._sock.sendall((json.dumps(msg, separators=(",", ":")) + "\n").encode())
        while True:
            resp = self._read_message()
            if resp is None:
                raise PlayheavyError("Inspector connection closed")
            event = self._decode_event_notification(resp)
            if event is not None:
                self._pending_events.append(event)
                continue
            if resp.get("jsonrpc") != "2.0":
                raise PlayheavyError(f"invalid JSON-RPC response for {method}")
            if resp.get("id") != request_id:
                raise PlayheavyError(f"unexpected response id for {method}: {resp.get('id')}")
            if "error" in resp:
                err = resp["error"]
                raise PlayheavyError(f"[{err['code']}] {err['message']}")
            result = resp.get("result", {})
            if not isinstance(result, dict):
                raise PlayheavyError(f"invalid result type for {method}: {type(result).__name__}")
            return result

    def list_elements(self) -> list[dict]:
        """Inspector に登録された全要素を取得する。"""
        resp = self._send("list")
        return resp.get("elements", [])

    def find(self, *, role: str | None = None, name: str | None = None) -> dict:
        """Inspector で要素を検索する。"""
        params = {}
        if role:
            params["role"] = role
        if name:
            params["name"] = name
        return self._send("find", **params)

    def screenshot(self) -> bytes:
        """スクリーンショット (PNG) を取得する (Inspector モード専用)。

        クライアント側で CGWindowListCreateImage を使用し、
        テスト対象アプリのウィンドウのみをキャプチャする。
        サーバー側 screencapture の権限問題を回避する。
        """
        if self._inspector_pid is None:
            resp = self.health()
            self._inspector_pid = resp.get("pid")
        if self._inspector_pid:
            try:
                return self._screenshot_by_pid(self._inspector_pid)
            except CaptureError:
                self._inspector_pid = None
                raise
        # PID が取得できない場合はサーバー側にフォールバック
        import base64
        resp = self._send("screenshot")
        return base64.b64decode(resp["image"])

    def _screenshot_by_pid(self, pid: int) -> bytes:
        """PID 指定でネイティブライブラリ経由のスクリーンショットを取得する。"""
        buf_size = 10 * 1024 * 1024  # 10MB
        buf = ctypes.create_string_buffer(buf_size)
        rc = _lib.ph_screenshot_pid(pid, buf, buf_size)
        if rc < 0:
            raise CaptureError(f"screenshot(pid={pid}): error code {rc}")
        return bytes(buf[:rc])

    def find_all(self, *, role: str | None = None, name: str | None = None) -> list[dict]:
        """Inspector で条件に一致する全要素を検索する。"""
        params = {}
        if role:
            params["role"] = role
        if name:
            params["name"] = name
        resp = self._send("find_all", **params)
        return resp.get("elements", [])

    def fill_element(self, eid: int, value: str):
        """Inspector で要素にテキストを設定する。fill(value, eid=eid) を推奨。"""
        self.fill(value, eid=eid)

    def type_text_inspector(self, text: str, *, eid: int | None = None):
        """Inspector でテキストを入力する。type_text(text, eid=eid) を推奨。"""
        self.type_text(text, eid=eid)

    def subscribe(self, event: str, eid: int | None = None):
        """イベントを購読する。"""
        params: dict = {"event": event}
        if eid is not None:
            params["eid"] = eid
        self._send("subscribe", **params)

    def unsubscribe(self, event: str):
        """イベント購読を解除する。"""
        self._send("unsubscribe", event=event)

    def health(self) -> dict:
        """ヘルスチェック。アプリの初期化完了状態と要素数を返す。"""
        return self._send("health")

    def wait_until_ready(self, timeout_ms: int = 10000, poll_ms: int = 100):
        """アプリが ready になるまでポーリング待機する。タイムアウト時は例外。"""
        import time
        deadline = time.monotonic() + timeout_ms / 1000.0
        interval = poll_ms / 1000.0
        while time.monotonic() < deadline:
            try:
                resp = self.health()
                if resp.get("ready"):
                    return resp
            except (PlayheavyError, OSError, json.JSONDecodeError):
                pass
            time.sleep(interval)
        raise TimeoutError(f"wait_until_ready: タイムアウト ({timeout_ms}ms)")

    def read_event(self, timeout: float = 5.0) -> dict | None:
        """サーバーからの JSON-RPC 2.0 Notification イベントを1件読み取る。タイムアウト時は None。"""
        if self._pending_events:
            return self._pending_events.pop(0)
        import select
        ready, _, _ = select.select([self._sock], [], [], timeout)
        if not ready:
            return None
        msg = self._read_message()
        if msg is None:
            return None
        event = self._decode_event_notification(msg)
        if event is not None:
            return event
        return msg

    # ================================================================

    def close(self):
        """リソースを解放する。"""
        if hasattr(self, "_rfile") and self._rfile:
            self._rfile.close()
            self._rfile = None
        if hasattr(self, "_sock") and self._sock:
            self._sock.close()
            self._sock = None
        if hasattr(self, "_handle") and self._handle:
            _lib.ph_app_destroy(self._handle)
            self._handle = None

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()
