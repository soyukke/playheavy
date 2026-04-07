"""playheavy pytest プラグイン — fixture とフック。

pyproject.toml に以下を追加して有効化:

    [project.entry-points.pytest11]
    playheavy = "playheavy.pytest_plugin"

使い方:
    def test_submit(app):
        submit = app.locator(role="AXButton", title="Submit")
        submit.click()
        submit.expect_text("OK")

    # conftest.py で app fixture をオーバーライド:
    @pytest.fixture
    def app():
        with App.launch("MyApp") as a:
            yield a
"""

import pytest

from playheavy import App
from playheavy.trace import Report


def pytest_addoption(parser):
    group = parser.getgroup("playheavy", "playheavy E2E テスト")
    group.addoption(
        "--ph-trace",
        default=None,
        metavar="PATH",
        help="HTML トレースレポートの出力先 (例: /tmp/trace.html)",
    )
    group.addoption(
        "--ph-pid",
        default=None,
        type=int,
        metavar="PID",
        help="テスト対象アプリの PID",
    )
    group.addoption(
        "--ph-app",
        default=None,
        metavar="NAME",
        help="テスト対象アプリ名 (自動起動)",
    )
    group.addoption(
        "--ph-port",
        default=None,
        type=int,
        metavar="PORT",
        help="Inspector プロトコルのポート番号",
    )
    group.addoption(
        "--ph-timeout",
        default=5000,
        type=int,
        metavar="MS",
        help="デフォルトタイムアウト (ms, デフォルト: 5000)",
    )


# ================================================================
# fixture
# ================================================================


@pytest.fixture(scope="session")
def playheavy_report(request):
    """セッション全体の HTML トレースレポート。

    --ph-trace を指定した場合のみレポートを生成する。
    """
    trace_path = request.config.getoption("--ph-trace")
    if not trace_path:
        yield None
        return

    report = Report("playheavy E2E テスト")
    yield report
    report.save(trace_path)
    print(f"\nplayheavy trace: {trace_path}")


@pytest.fixture
def app(request):
    """テスト対象アプリの App インスタンスを提供する fixture。

    接続方法は CLI オプションで指定:
        --ph-pid PID      : 既存プロセスに接続
        --ph-app NAME     : アプリを起動して接続
        --ph-port PORT    : Inspector プロトコルで接続

    テスト失敗時は自動でスクリーンショットを保存する (--ph-trace 有効時)。

    conftest.py でオーバーライドして独自の接続ロジックを使うことも可能:

        @pytest.fixture
        def app():
            proc = subprocess.Popen(["./my_app"])
            time.sleep(1)
            with App(pid=proc.pid) as a:
                yield a
            proc.terminate()
    """
    config = request.config
    timeout = config.getoption("--ph-timeout")
    pid = config.getoption("--ph-pid")
    app_name = config.getoption("--ph-app")
    port = config.getoption("--ph-port")

    if pid:
        _app = App(pid=pid, timeout_ms=timeout)
    elif app_name:
        _app = App.launch(app_name, timeout_ms=timeout)
    elif port:
        _app = App.connect(port=port)
    else:
        pytest.skip(
            "playheavy: --ph-pid, --ph-app, --ph-port のいずれかを指定してください"
        )
        return  # unreachable, but satisfies type checker

    yield _app
    _app.close()


@pytest.fixture(autouse=True)
def _playheavy_test_wrapper(request, playheavy_report):
    """テスト失敗時にレポートへエラー情報を記録する。"""
    if playheavy_report is None:
        yield
        return

    test_name = request.node.name
    with playheavy_report.test(test_name) as tc:
        request._playheavy_tc = tc
        yield
