"""playheavy トレースレポート — 複数テストケース対応 HTML レポート生成

Usage:
    from playheavy.trace import Report

    report = Report("Counter App テスト")

    with report.test("初期値確認") as t:
        t.step("get_text", "Counter == 0", screenshot=app.screenshot())

    with report.test("インクリメント") as t:
        app.click(name="+")
        t.step("click(+)", "Counter → 1", screenshot=app.screenshot())

    report.save("/tmp/report.html")
"""

import base64
import html as html_mod
import time
from contextlib import contextmanager


class TestCase:
    """1つのテストケースのステップを記録する。"""

    def __init__(self, name: str, start: float):
        self.name = name
        self.steps: list[dict] = []
        self.start = start
        self.test_start = time.time()
        self.duration = 0.0
        self.success = True
        self.error: str | None = None

    def step(self, action: str, detail: str = "", *,
             success: bool = True, screenshot: bytes | None = None):
        self.steps.append({
            "action": action,
            "detail": detail,
            "success": success,
            "time": time.time() - self.start,
            "screenshot": screenshot,
        })
        if not success:
            self.success = False

    def _finish(self, error: str | None = None):
        self.duration = time.time() - self.test_start
        if error:
            self.success = False
            self.error = error


class Report:
    """複数テストケースを1つの HTML レポートにまとめる。"""

    def __init__(self, name: str):
        self.name = name
        self.tests: list[TestCase] = []
        self.start = time.time()

    @contextmanager
    def test(self, name: str):
        tc = TestCase(name, self.start)
        self.tests.append(tc)
        try:
            yield tc
        except Exception as e:
            tc._finish(error=str(e))
            raise
        else:
            tc._finish()

    def save(self, path: str):
        total = time.time() - self.start
        passed = sum(1 for t in self.tests if t.success)
        failed = len(self.tests) - passed
        all_pass = failed == 0

        summary_cls = "pass" if all_pass else "fail"
        if all_pass:
            summary_text = f"ALL PASSED — {passed} tests in {total:.3f}s"
        else:
            summary_text = f"{failed} FAILED, {passed} passed — {len(self.tests)} tests in {total:.3f}s"

        tests_html = ""
        for ti, tc in enumerate(self.tests):
            tc_cls = "pass" if tc.success else "fail"
            tc_icon = "+" if tc.success else "x"
            step_count = len(tc.steps)

            steps_html = ""
            for si, s in enumerate(tc.steps):
                s_cls = "pass" if s["success"] else "fail"
                status = "PASS" if s["success"] else "FAIL"
                detail = html_mod.escape(s["detail"])

                img_tag = ""
                if s["screenshot"]:
                    b64 = base64.b64encode(s["screenshot"]).decode()
                    img_tag = (
                        f'<div class="screenshot">'
                        f'<img src="data:image/png;base64,{b64}" loading="lazy" />'
                        f'</div>'
                    )

                steps_html += f"""
      <div class="step {s_cls}">
        <div class="step-header">
          <span class="step-num">#{si + 1}</span>
          <span class="step-action">{s['action']}</span>
          <span class="step-detail">{detail}</span>
          <span class="step-status">{status}</span>
          <span class="step-time">{s['time']:.3f}s</span>
        </div>
        {img_tag}
      </div>"""

            error_html = ""
            if tc.error:
                error_html = f'<div class="error">{html_mod.escape(tc.error)}</div>'

            tests_html += f"""
<details class="test-case {tc_cls}" {"open" if not tc.success else ""}>
  <summary>
    <span class="tc-icon {tc_cls}">{tc_icon}</span>
    <span class="tc-name">{html_mod.escape(tc.name)}</span>
    <span class="tc-meta">{step_count} steps — {tc.duration:.3f}s</span>
  </summary>
  <div class="tc-body">
    {error_html}
    {steps_html}
  </div>
</details>"""

        page = f"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>{html_mod.escape(self.name)}</title>
<style>
* {{ box-sizing: border-box; }}
body {{ font-family: -apple-system, BlinkMacSystemFont, sans-serif;
       max-width: 900px; margin: 40px auto; padding: 0 20px;
       background: #f5f5f7; color: #1d1d1f; }}
h1 {{ font-size: 1.5em; margin-bottom: 8px; }}
.summary {{ padding: 14px 18px; border-radius: 8px; margin-bottom: 24px;
           font-weight: 600; font-size: 1em; }}
.summary.pass {{ background: #d4edda; color: #155724; }}
.summary.fail {{ background: #f8d7da; color: #721c24; }}

.test-case {{ background: #fff; border-radius: 8px; margin-bottom: 12px;
             box-shadow: 0 1px 3px rgba(0,0,0,0.08); }}
.test-case summary {{ padding: 12px 16px; cursor: pointer; display: flex;
                     align-items: center; gap: 10px; font-size: 0.95em;
                     list-style: none; }}
.test-case summary::-webkit-details-marker {{ display: none; }}
.test-case summary::before {{ content: "\\25B6"; font-size: 0.7em; color: #86868b;
                             transition: transform 0.15s; }}
.test-case[open] summary::before {{ transform: rotate(90deg); }}
.tc-icon {{ font-weight: 700; width: 20px; text-align: center; }}
.tc-icon.pass {{ color: #28a745; }}
.tc-icon.fail {{ color: #dc3545; }}
.tc-name {{ font-weight: 600; flex: 1; }}
.tc-meta {{ color: #86868b; font-size: 0.85em; }}

.tc-body {{ padding: 4px 16px 12px; }}
.error {{ background: #f8d7da; color: #721c24; padding: 8px 12px;
         border-radius: 6px; margin-bottom: 8px; font-size: 0.9em; }}

.step {{ background: #fafafa; border-radius: 6px; margin-bottom: 8px;
        overflow: hidden; border: 1px solid #f0f0f0; }}
.step-header {{ display: flex; align-items: center; gap: 10px;
               padding: 8px 12px; font-size: 0.85em; }}
.step-num {{ color: #86868b; font-weight: 600; min-width: 24px; }}
.step-action {{ font-weight: 600; min-width: 130px; }}
.step-detail {{ flex: 1; color: #515154; }}
.step-status {{ font-weight: 700; min-width: 36px; text-align: right; }}
.step.pass .step-status {{ color: #28a745; }}
.step.fail .step-status {{ color: #dc3545; }}
.step-time {{ color: #86868b; min-width: 56px; text-align: right; }}

.screenshot {{ padding: 6px 12px 8px; background: #fff;
              border-top: 1px solid #f0f0f0; }}
.screenshot img {{ max-width: 100%; border-radius: 4px;
                  border: 1px solid #e0e0e0; }}
</style></head><body>
<h1>{html_mod.escape(self.name)}</h1>
<div class="summary {summary_cls}">{summary_text}</div>
{tests_html}
</body></html>"""
        with open(path, "w") as f:
            f.write(page)
