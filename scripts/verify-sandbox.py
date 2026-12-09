#!/usr/bin/env python3
"""Offline smoke test for the imyai Tencent Cloud AGS custom sandbox image."""

import importlib
import os
import pwd
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REQUIRED_BINARIES = [
    "libreoffice",
    "pdftoppm",
    "pdfinfo",
    "pandoc",
    "ffmpeg",
    "chromium",
    "playwright",
    "tesseract",
    "dot",
    "node",
    "npm",
    "fc-list",
    "fc-match",
    "git",
    "zip",
    "unzip",
    "jq",
]

REQUIRED_PYTHON_MODULES = [
    "numpy",
    "pandas",
    "scipy",
    "matplotlib",
    "seaborn",
    "PIL",
    "openpyxl",
    "xlsxwriter",
    "docx",
    "pptx",
    "reportlab",
    "fpdf",
    "weasyprint",
    "pypdf",
    "pdfplumber",
    "chardet",
    "lxml",
    "defusedxml",
    "jinja2",
    "markdown",
    "bs4",
    "yaml",
    "tabulate",
    "playwright",
]


def run_cmd(cmd, cwd=None):
    return subprocess.run(
        cmd,
        cwd=cwd,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        check=False,
    )


def find_cjk_font():
    res = run_cmd(["fc-list", ":lang=zh", "file", "family"])
    if res.returncode != 0:
        return None
    candidates = []
    for line in res.stdout.splitlines():
        if ":" in line:
            font_path = line.split(":", 1)[0].strip()
            if font_path and os.path.exists(font_path):
                candidates.append(font_path)
    # ReportLab TTFont only supports TrueType outlines (.ttf or TrueType .ttc like wqy-zenhei),
    # not OpenType/CFF PostScript outlines under /usr/share/fonts/opentype/.
    for font_path in candidates:
        lower = font_path.lower()
        if lower.endswith(".ttf") or "/truetype/" in lower:
            return font_path
    return candidates[0] if candidates else None


def main():
    failures = []

    def check(name, fn):
        try:
            detail = fn()
            suffix = f" ({detail})" if detail else ""
            print(f"[PASS] {name}{suffix}")
        except Exception as exc:
            failures.append((name, str(exc)))
            print(f"[FAIL] {name}: {exc}")

    def check_envd():
        envd_path = "/usr/bin/envd"
        if not os.path.isfile(envd_path):
            raise RuntimeError(f"{envd_path} missing")
        if not os.access(envd_path, os.X_OK):
            raise RuntimeError(f"{envd_path} is not executable")
        return envd_path

    def check_user_and_workspace():
        pw = pwd.getpwnam("user")
        ws_link = Path("/workspace")
        if not ws_link.is_symlink():
            raise RuntimeError("/workspace is not a symlink")
        resolved = str(ws_link.resolve())
        expected = "/home/user/workspace"
        if resolved != expected:
            raise RuntimeError(f"/workspace resolves to {resolved}, expected {expected}")
        if not os.path.isdir("/home/user/workspace/output"):
            raise RuntimeError("/home/user/workspace/output missing")

        if os.geteuid() == 0:
            res = run_cmd(
                [
                    "su",
                    "-s",
                    "/bin/bash",
                    "user",
                    "-c",
                    "test -w /workspace && test -w /home/user/workspace/output",
                ]
            )
            if res.returncode != 0:
                raise RuntimeError(f"user write check failed: {res.stderr.strip()}")
        else:
            if not (os.access("/workspace", os.W_OK) and os.access("/home/user/workspace/output", os.W_OK)):
                raise RuntimeError("current user cannot write to /workspace or /home/user/workspace/output")
        return f"uid={pw.pw_uid}, /workspace -> {resolved}"

    def check_binaries():
        missing = [b for b in REQUIRED_BINARIES if shutil.which(b) is None]
        if missing:
            raise RuntimeError(f"missing binaries: {', '.join(missing)}")
        return f"{len(REQUIRED_BINARIES)} binaries present"

    def check_fonts():
        zh_res = run_cmd(["fc-list", ":lang=zh"])
        if zh_res.returncode != 0 or not zh_res.stdout.strip():
            raise RuntimeError("fc-list :lang=zh returned no Chinese fonts")
        match_res = run_cmd(["fc-match", "Microsoft YaHei"])
        if match_res.returncode != 0 or not match_res.stdout.strip():
            raise RuntimeError("fc-match 'Microsoft YaHei' returned empty")
        matched = match_res.stdout.strip()
        if "Noto" not in matched and "WenQuanYi" not in matched and "CJK" not in matched:
            raise RuntimeError(f"unexpected Microsoft YaHei fallback: {matched}")
        return f"Microsoft YaHei -> {matched}"

    def check_python_imports():
        missing = []
        for mod in REQUIRED_PYTHON_MODULES:
            try:
                importlib.import_module(mod)
            except Exception as exc:
                missing.append(f"{mod} ({exc})")
        if missing:
            raise RuntimeError("; ".join(missing))
        return f"{len(REQUIRED_PYTHON_MODULES)} modules imported"

    def check_e2e_generation():
        with tempfile.TemporaryDirectory(prefix="imyai-verify-") as tmp:
            tmp_dir = Path(tmp)

            # 1. openpyxl multi-sheet workbook with formula
            import openpyxl

            wb = openpyxl.Workbook()
            ws1 = wb.active
            ws1.title = "汇总"
            ws1.append(["项目", "金额"])
            ws1.append(["一月", 100])
            ws1.append(["二月", 250])
            ws1.append(["三月", 150])
            ws1.append(["合计", "=SUM(B2:B4)"])
            ws2 = wb.create_sheet("明细")
            ws2.append(["说明", "中文表格测试"])
            xlsx_path = tmp_dir / "test.xlsx"
            wb.save(xlsx_path)
            reloaded_wb = openpyxl.load_workbook(xlsx_path, data_only=False)
            if len(reloaded_wb.sheetnames) != 2 or reloaded_wb["汇总"]["B5"].value != "=SUM(B2:B4)":
                raise RuntimeError("openpyxl roundtrip verification failed")

            # 2. python-docx + LibreOffice PDF + pdftoppm PNG
            import docx

            doc = docx.Document()
            doc.add_heading("中文测试报告", level=1)
            doc.add_paragraph("这是一段用于验证 LibreOffice 与中文字体渲染的测试文本。")
            docx_path = tmp_dir / "test.docx"
            doc.save(docx_path)
            reloaded_doc = docx.Document(docx_path)
            if len(reloaded_doc.paragraphs) < 2:
                raise RuntimeError("python-docx roundtrip verification failed")

            lo_res = run_cmd(
                [
                    "libreoffice",
                    "--headless",
                    f"-env:UserInstallation=file://{tmp_dir / 'lo_profile'}",
                    "--convert-to",
                    "pdf",
                    "--outdir",
                    str(tmp_dir),
                    str(docx_path),
                ]
            )
            lo_pdf = tmp_dir / "test.pdf"
            if lo_res.returncode != 0 or not lo_pdf.is_file() or lo_pdf.stat().st_size < 1000:
                raise RuntimeError(f"libreoffice pdf export failed: {lo_res.stderr or lo_res.stdout}")

            ppm_prefix = tmp_dir / "page"
            ppm_res = run_cmd(["pdftoppm", "-png", "-f", "1", "-l", "1", str(lo_pdf), str(ppm_prefix)])
            png_pages = list(tmp_dir.glob("page*.png"))
            if ppm_res.returncode != 0 or not png_pages or png_pages[0].stat().st_size < 1000:
                raise RuntimeError(f"pdftoppm failed: {ppm_res.stderr or ppm_res.stdout}")

            # 3. python-pptx
            from pptx import Presentation

            prs = Presentation()
            slide = prs.slides.add_slide(prs.slide_layouts[0])
            slide.shapes.title.text = "中文演示文稿"
            pptx_path = tmp_dir / "test.pptx"
            prs.save(pptx_path)
            reloaded_prs = Presentation(pptx_path)
            if len(reloaded_prs.slides) != 1:
                raise RuntimeError("python-pptx roundtrip verification failed")

            # 4. WeasyPrint HTML -> PDF + pypdf/pdfplumber check
            import pypdf
            import pdfplumber
            from weasyprint import HTML

            wp_pdf = tmp_dir / "weasyprint.pdf"
            HTML(
                string="""<!doctype html>
<html><head><meta charset="utf-8"><style>
body { font-family: "Microsoft YaHei", "Noto Sans CJK SC", sans-serif; }
</style></head><body><h1>中文 PDF 测试</h1><p>WeasyPrint 离线渲染正常。</p></body></html>"""
            ).write_pdf(str(wp_pdf))
            if not wp_pdf.is_file() or not wp_pdf.read_bytes().startswith(b"%PDF-"):
                raise RuntimeError("weasyprint output invalid PDF header")
            reader = pypdf.PdfReader(str(wp_pdf))
            if len(reader.pages) < 1:
                raise RuntimeError("weasyprint PDF has 0 pages")
            with pdfplumber.open(str(wp_pdf)) as plumbed:
                if len(plumbed.pages) < 1:
                    raise RuntimeError("pdfplumber failed to open weasyprint PDF")

            # 5. ReportLab CJK PDF
            from reportlab.pdfbase import pdfmetrics
            from reportlab.pdfbase.ttfonts import TTFont
            from reportlab.pdfgen import canvas

            font_file = find_cjk_font()
            if not font_file:
                raise RuntimeError("could not locate CJK font file via fc-list")
            if font_file.lower().endswith(".ttc"):
                pdfmetrics.registerFont(TTFont("SandboxCJK", font_file, subfontIndex=0))
            else:
                pdfmetrics.registerFont(TTFont("SandboxCJK", font_file))
            rl_pdf = tmp_dir / "reportlab.pdf"
            c = canvas.Canvas(str(rl_pdf))
            c.setFont("SandboxCJK", 14)
            c.drawString(72, 720, "ReportLab 中文 PDF 验证")
            c.save()
            if not rl_pdf.is_file() or not rl_pdf.read_bytes().startswith(b"%PDF-"):
                raise RuntimeError("reportlab output invalid PDF header")

            # 6. Matplotlib CJK + negative tick rendering
            import matplotlib

            matplotlib.use("Agg")
            import matplotlib.pyplot as plt

            fig, ax = plt.subplots(figsize=(4, 3))
            ax.plot([-2, -1, 0, 1, 2], [-4, -1, 0, 1, 4])
            ax.set_title("中文图表与负号测试")
            chart_path = tmp_dir / "chart.png"
            fig.savefig(chart_path, dpi=120)
            plt.close(fig)
            if not chart_path.is_file() or chart_path.stat().st_size <= 5 * 1024:
                raise RuntimeError("matplotlib chart PNG missing or too small")

            # 7. Node.js 20.x check
            node_res = run_cmd(
                ["node", "-e", "console.log(JSON.stringify({ok:true,node:process.version}))"]
            )
            if node_res.returncode != 0 or '"ok":true' not in node_res.stdout:
                raise RuntimeError(f"node check failed: {node_res.stderr or node_res.stdout}")

            # 8. Playwright Chromium headless screenshot check
            from playwright.sync_api import sync_playwright

            pw_png = tmp_dir / "playwright.png"
            with sync_playwright() as p:
                browser = p.chromium.launch(
                    headless=True,
                    args=["--no-sandbox", "--disable-dev-shm-usage"],
                )
                page = browser.new_page(viewport={"width": 640, "height": 360})
                page.set_content(
                    '<!doctype html><html><body style="font-family:Microsoft YaHei,Noto Sans CJK SC,sans-serif;background:#111;color:#fff;padding:24px"><h1>Chromium 离线渲染正常</h1></body></html>'
                )
                page.screenshot(path=str(pw_png))
                browser.close()
            if not pw_png.is_file() or pw_png.stat().st_size < 1000:
                raise RuntimeError("playwright chromium screenshot missing or too small")

        return "xlsx/docx/libreoffice/pdftoppm/pptx/weasyprint/reportlab/matplotlib/node/playwright ok"

    check("envd binary", check_envd)
    check("user and workspace", check_user_and_workspace)
    check("system binaries", check_binaries)
    check("chinese fonts", check_fonts)
    check("python imports", check_python_imports)
    check("offline e2e generation", check_e2e_generation)

    if failures:
        print(f"\nVerification FAILED ({len(failures)} error(s)).", file=sys.stderr)
        sys.exit(1)

    print("\nAll sandbox image checks PASSED.")


if __name__ == "__main__":
    main()
