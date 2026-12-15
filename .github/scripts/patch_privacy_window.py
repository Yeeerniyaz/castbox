#!/usr/bin/env python3
"""Patches WindowInjection/dllmain.cpp in RustDeskTempTopMostWindow with the Castbox privacy overlay."""
import sys


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "WindowInjection/dllmain.cpp"
    src = open(path, "r", encoding="utf-8-sig").read()

    old_brush = "(HBRUSH)GetStockObject(BLACK_BRUSH);"
    assert old_brush in src, "BLACK_BRUSH marker not found"
    src = src.replace(old_brush, "(HBRUSH)CreateSolidBrush(RGB(10, 15, 30));", 1)

    start_marker = "VOID OnPaintGdiPlus(HWND hwnd, HDC hdc)"
    end_marker = "#ifdef WINDOWINJECTION_EXPORTS"
    # Match the function definition (last occurrence), not the forward declaration
    i0 = src.rindex(start_marker)
    assert src[i0 + len(start_marker):i0 + len(start_marker) + 1] != ";", "Matched forward decl!"
    i1 = src.index(end_marker, i0)

    replacement = r'''static void AddRoundedRectPath(Gdiplus::GraphicsPath& path, Gdiplus::REAL x, Gdiplus::REAL y, Gdiplus::REAL w, Gdiplus::REAL h, Gdiplus::REAL r)
{
    Gdiplus::REAL d = r * 2.0f;
    path.Reset();
    path.AddArc(x, y, d, d, 180.0f, 90.0f);
    path.AddArc(x + w - d, y, d, d, 270.0f, 90.0f);
    path.AddArc(x + w - d, y + h - d, d, d, 0.0f, 90.0f);
    path.AddArc(x, y + h - d, d, d, 90.0f, 90.0f);
    path.CloseFigure();
}

VOID OnPaintGdiPlus(HWND hwnd, HDC hdc)
{
    if (!hdc) return;
    (void)g_bitmapLoader.GetBitmap();
    RECT rcClient;
    if (FALSE == GetClientRect(hwnd, &rcClient)) return;

    const Gdiplus::REAL cw = static_cast<Gdiplus::REAL>(rcClient.right - rcClient.left);
    const Gdiplus::REAL ch = static_cast<Gdiplus::REAL>(rcClient.bottom - rcClient.top);
    if (cw <= 0.0f || ch <= 0.0f) return;

    Gdiplus::Graphics graphics(hdc);
    graphics.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
    graphics.SetTextRenderingHint(Gdiplus::TextRenderingHintClearTypeGridFit);

    Gdiplus::LinearGradientBrush bgBrush(
        Gdiplus::PointF(0.0f, 0.0f),
        Gdiplus::PointF(cw, ch),
        Gdiplus::Color(255, 10, 15, 30),
        Gdiplus::Color(255, 14, 24, 48));
    graphics.FillRectangle(&bgBrush, 0.0f, 0.0f, cw, ch);

    Gdiplus::REAL s = cw / 1280.0f;
    if (s < 0.72f) s = 0.72f;
    if (s > 1.55f) s = 1.55f;

    const Gdiplus::REAL maxW = cw * 0.82f;
    const Gdiplus::REAL cardW = (620.0f * s < maxW) ? (620.0f * s) : maxW;
    const Gdiplus::REAL cardH = 310.0f * s;
    const Gdiplus::REAL cardX = (cw - cardW) * 0.5f;
    const Gdiplus::REAL cardY = (ch - cardH) * 0.5f;

    Gdiplus::GraphicsPath cardPath;
    AddRoundedRectPath(cardPath, cardX, cardY, cardW, cardH, 24.0f * s);
    Gdiplus::SolidBrush cardBrush(Gdiplus::Color(246, 17, 26, 49));
    graphics.FillPath(&cardBrush, &cardPath);

    Gdiplus::Pen borderPen(Gdiplus::Color(115, 30, 94, 255), 1.6f * s);
    graphics.DrawPath(&borderPen, &cardPath);

    const Gdiplus::REAL iconSz = 56.0f * s;
    const Gdiplus::REAL iconX = (cw - iconSz) * 0.5f;
    const Gdiplus::REAL iconY = cardY + 34.0f * s;
    Gdiplus::GraphicsPath iconPath;
    AddRoundedRectPath(iconPath, iconX, iconY, iconSz, iconSz, 16.0f * s);
    Gdiplus::SolidBrush accentBrush(Gdiplus::Color(255, 30, 94, 255));
    graphics.FillPath(&accentBrush, &iconPath);

    Gdiplus::Pen lockPen(Gdiplus::Color(255, 255, 255, 255), 2.5f * s);
    const Gdiplus::REAL shX = iconX + iconSz * 0.34f;
    const Gdiplus::REAL shW = iconSz * 0.32f;
    graphics.DrawArc(&lockPen, shX, iconY + iconSz * 0.23f, shW, iconSz * 0.28f, 180.0f, 180.0f);
    Gdiplus::GraphicsPath bodyPath;
    AddRoundedRectPath(bodyPath, iconX + iconSz * 0.27f, iconY + iconSz * 0.43f, iconSz * 0.46f, iconSz * 0.33f, 5.0f * s);
    Gdiplus::SolidBrush whiteBrush(Gdiplus::Color(255, 255, 255, 255));
    graphics.FillPath(&whiteBrush, &bodyPath);

    Gdiplus::FontFamily fontFamily(L"Segoe UI");
    Gdiplus::StringFormat fmt;
    fmt.SetAlignment(Gdiplus::StringAlignmentCenter);

    Gdiplus::Font badgeFont(&fontFamily, 12.5f * s, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
    Gdiplus::SolidBrush badgeTextBrush(Gdiplus::Color(255, 110, 168, 254));
    graphics.DrawString(
        L"CASTBOX  \u00B7  \u0420\u0415\u0416\u0418\u041C \u041A\u041E\u041D\u0424\u0418\u0414\u0415\u041D\u0426\u0418\u0410\u041B\u042C\u041D\u041E\u0421\u0422\u0418",
        -1, &badgeFont,
        Gdiplus::RectF(cardX + 20.0f, cardY + 106.0f * s, cardW - 40.0f, 24.0f * s),
        &fmt, &badgeTextBrush);

    Gdiplus::Font titleFont(&fontFamily, 26.0f * s, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
    graphics.DrawString(
        L"\u042D\u043A\u0440\u0430\u043D \u0432\u0440\u0435\u043C\u0435\u043D\u043D\u043E \u0441\u043A\u0440\u044B\u0442",
        -1, &titleFont,
        Gdiplus::RectF(cardX + 20.0f, cardY + 138.0f * s, cardW - 40.0f, 38.0f * s),
        &fmt, &whiteBrush);

    Gdiplus::Font bodyFont(&fontFamily, 14.5f * s, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
    Gdiplus::SolidBrush mutedBrush(Gdiplus::Color(255, 168, 180, 200));
    graphics.DrawString(
        L"\u0418\u0434\u0451\u0442 \u0443\u0434\u0430\u043B\u0451\u043D\u043D\u043E\u0435 \u043E\u0431\u0441\u043B\u0443\u0436\u0438\u0432\u0430\u043D\u0438\u0435.\n\u0418\u0437\u043E\u0431\u0440\u0430\u0436\u0435\u043D\u0438\u0435 \u043D\u0430 \u043C\u043E\u043D\u0438\u0442\u043E\u0440\u0435 \u0437\u0430\u0449\u0438\u0449\u0435\u043D\u043E \u043E\u0442 \u043F\u043E\u0441\u0442\u043E\u0440\u043E\u043D\u043D\u0438\u0445.",
        -1, &bodyFont,
        Gdiplus::RectF(cardX + 32.0f, cardY + 184.0f * s, cardW - 64.0f, 54.0f * s),
        &fmt, &mutedBrush);

    Gdiplus::Font footFont(&fontFamily, 12.0f * s, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
    Gdiplus::SolidBrush dimBrush(Gdiplus::Color(255, 100, 116, 139));
    graphics.DrawString(
        L"castbox.nrty.dev",
        -1, &footFont,
        Gdiplus::RectF(cardX + 20.0f, cardY + 260.0f * s, cardW - 40.0f, 22.0f * s),
        &fmt, &dimBrush);
}

'''
    out = src[:i0] + replacement + src[i1:]
    open(path, "w", encoding="utf-8-sig").write(out)
    print("Patched Castbox Privacy Window:", path)


if __name__ == "__main__":
    main()
