// The part of the GDI+ flat API that PlasmaCutCam uses. gdiplusflat.h is C++-only, so the
// declarations are repeated here for Swift. Everything is exported by gdiplus.dll.
// Only plain C types are used (no Windows typedefs), so nothing clashes with Swift's WinSDK module:
// handles are void *, ARGB is a 32-bit unsigned int, strings are UTF-16 (unsigned short).
#pragma once
#include <stdint.h>

#define PCC_GDIP __stdcall
typedef struct { unsigned long Data1; unsigned short Data2, Data3; unsigned char Data4[8]; } PccCLSID;

typedef struct GpGraphics GpGraphics;
typedef struct GpPen GpPen;
typedef struct GpBrush GpBrush;
typedef struct GpPath GpPath;
typedef struct GpImage GpImage;
typedef struct GpFontFamily GpFontFamily;
typedef struct GpFont GpFont;
typedef struct GpStringFormat GpStringFormat;
typedef struct { float X, Y, Width, Height; } PccRectF;

typedef struct {
    unsigned int GdiplusVersion;
    void *DebugEventCallback;
    int SuppressBackgroundThread;
    int SuppressExternalCodecs;
} PccGdiplusStartupInput;

int PCC_GDIP GdiplusStartup(uintptr_t *token, const PccGdiplusStartupInput *input, void *output);
void PCC_GDIP GdiplusShutdown(uintptr_t token);

int PCC_GDIP GdipCreateFromHDC(void *hdc, GpGraphics **graphics);
int PCC_GDIP GdipDeleteGraphics(GpGraphics *graphics);
int PCC_GDIP GdipSetSmoothingMode(GpGraphics *graphics, int mode);
int PCC_GDIP GdipSetPixelOffsetMode(GpGraphics *graphics, int mode);
int PCC_GDIP GdipGraphicsClear(GpGraphics *graphics, unsigned int color);
int PCC_GDIP GdipTranslateWorldTransform(GpGraphics *graphics, float dx, float dy, int order);
int PCC_GDIP GdipScaleWorldTransform(GpGraphics *graphics, float sx, float sy, int order);

int PCC_GDIP GdipCreatePen1(unsigned int color, float width, int unit, GpPen **pen);
int PCC_GDIP GdipDeletePen(GpPen *pen);
int PCC_GDIP GdipSetPenColor(GpPen *pen, unsigned int color);
int PCC_GDIP GdipSetPenWidth(GpPen *pen, float width);
int PCC_GDIP GdipSetPenDashStyle(GpPen *pen, int style);
int PCC_GDIP GdipSetPenDashArray(GpPen *pen, const float *dash, int count);
int PCC_GDIP GdipSetPenLineCap197819(GpPen *pen, int startCap, int endCap, int dashCap);
int PCC_GDIP GdipSetPenLineJoin(GpPen *pen, int lineJoin);

int PCC_GDIP GdipCreateSolidFill(unsigned int color, GpBrush **brush);
int PCC_GDIP GdipSetSolidFillColor(GpBrush *brush, unsigned int color);
int PCC_GDIP GdipDeleteBrush(GpBrush *brush);

int PCC_GDIP GdipCreatePath(int fillMode, GpPath **path);
int PCC_GDIP GdipDeletePath(GpPath *path);
int PCC_GDIP GdipResetPath(GpPath *path);
int PCC_GDIP GdipStartPathFigure(GpPath *path);
int PCC_GDIP GdipClosePathFigure(GpPath *path);
int PCC_GDIP GdipAddPathLine(GpPath *path, float x1, float y1, float x2, float y2);
int PCC_GDIP GdipAddPathArc(GpPath *path, float x, float y, float width, float height, float startAngle, float sweepAngle);
int PCC_GDIP GdipGetPointCount(GpPath *path, int *count);

int PCC_GDIP GdipDrawPath(GpGraphics *graphics, GpPen *pen, GpPath *path);
int PCC_GDIP GdipFillPath(GpGraphics *graphics, GpBrush *brush, GpPath *path);
int PCC_GDIP GdipFillRectangle(GpGraphics *graphics, GpBrush *brush, float x, float y, float width, float height);
int PCC_GDIP GdipDrawRectangle(GpGraphics *graphics, GpPen *pen, float x, float y, float width, float height);
int PCC_GDIP GdipFillEllipse(GpGraphics *graphics, GpBrush *brush, float x, float y, float width, float height);
int PCC_GDIP GdipDrawEllipse(GpGraphics *graphics, GpPen *pen, float x, float y, float width, float height);

// Text (the dimension labels)
int PCC_GDIP GdipSaveGraphics(GpGraphics *graphics, unsigned int *state);
int PCC_GDIP GdipRestoreGraphics(GpGraphics *graphics, unsigned int state);
int PCC_GDIP GdipResetWorldTransform(GpGraphics *graphics);
int PCC_GDIP GdipSetTextRenderingHint(GpGraphics *graphics, int mode);
int PCC_GDIP GdipCreateFontFamilyFromName(const unsigned short *name, void *fontCollection, GpFontFamily **family);
int PCC_GDIP GdipDeleteFontFamily(GpFontFamily *family);
int PCC_GDIP GdipCreateFont(const GpFontFamily *family, float emSize, int style, int unit, GpFont **font);
int PCC_GDIP GdipDeleteFont(GpFont *font);
int PCC_GDIP GdipStringFormatGetGenericTypographic(GpStringFormat **format);
int PCC_GDIP GdipMeasureString(GpGraphics *graphics, const unsigned short *string, int length, const GpFont *font,
                               const PccRectF *layoutRect, const GpStringFormat *format, PccRectF *boundingBox,
                               int *codepointsFitted, int *linesFilled);
int PCC_GDIP GdipDrawString(GpGraphics *graphics, const unsigned short *string, int length, const GpFont *font,
                            const PccRectF *layoutRect, const GpStringFormat *format, const GpBrush *brush);

int PCC_GDIP GdipCreateBitmapFromHBITMAP(void *hbm, void *hpal, GpImage **bitmap);
int PCC_GDIP GdipCreateBitmapFromFile(const unsigned short *filename, GpImage **bitmap);
int PCC_GDIP GdipCreateHICONFromBitmap(GpImage *bitmap, void **hicon);
int PCC_GDIP GdipSaveImageToFile(GpImage *image, const unsigned short *filename, const PccCLSID *encoder, const void *params);
int PCC_GDIP GdipDisposeImage(GpImage *image);
int PCC_GDIP GdipGetImageWidth(GpImage *image, unsigned int *width);
int PCC_GDIP GdipGetImageHeight(GpImage *image, unsigned int *height);
int PCC_GDIP GdipSetInterpolationMode(GpGraphics *graphics, int mode);
int PCC_GDIP GdipDrawImageRectRectI(GpGraphics *graphics, GpImage *image, int dstx, int dsty, int dstwidth, int dstheight,
                                    int srcx, int srcy, int srcwidth, int srcheight, int srcUnit,
                                    const void *imageAttributes, void *callback, void *callbackData);

/// CLSID of the PNG encoder.
static inline PccCLSID PccPngEncoder(void) {
    PccCLSID c = { 0x557CF406, 0x1A04, 0x11D3, { 0x9A, 0x73, 0x00, 0x00, 0xF8, 0x1E, 0xF3, 0x2E } };
    return c;
}
