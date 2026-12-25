program pdfwrite_demo;

{ =====================================================================
  pdfwrite_demo —— pdfwrite 全功能演示（纯 FPC 控制台程序）

  用法（在 pdfviewer 项目根目录执行）：
    pdfwrite_demo.exe [输出文件.pdf]
  默认输出 samples/pdfwrite_demo.pdf；另生成 samples/pdfwrite_demo_reuse.pdf
  用于演示 StartDocument 的文档复用。

  覆盖内容：
    页 1-3：DrawWatermark（默认平铺 / 居中单个 / 0° 水平）
    页 4  ：SetDashPattern / SetLineCapStyle / SetLineJoinStyle /
            SetMiterLimit / PushGraphicsStack / PopGraphicsStack /
            ConcatMatrix / WriteRawContent / ClipPath / ClipPathEvenOdd
    页 5  ：AddFormXObject / DrawForm / AddAxialShading / AddRadialShading /
            PaintShading / AddTilingPattern / SetPatternFill / AddTextAnnotation
    复用页：StartDocument / DrawPolygon(AFill, AStroke)
  ===================================================================== }

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, Math, pdfwrite;

const
  FONT_FILE = 'C:\Windows\Fonts\simkai.ttf';
  FONT_NAME = 'WriterKai';

var
  D: TPDFDocument;
  P: TPDFWritePage;
  OutFile, ReuseFile: string;

procedure SectionTitle(APage: TPDFWritePage; const AText: string);
begin
  APage.SetFont(FONT_NAME, 7, True, False);
  APage.SetFillColor(20, 40, 90);
  APage.WriteText(20, 25, AText);
  APage.SetStrokeColor(140, 150, 180);
  APage.SetLineWidth(0.3);
  APage.DrawLine(20, 28, 190, 28);
  APage.SetFont(FONT_NAME, 4);
  APage.SetFillColor(40, 40, 40);
end;

procedure Note(APage: TPDFWritePage; AY: Double; const AText: string);
begin
  APage.SetFont(FONT_NAME, 3.5);
  APage.SetFillColor(80, 80, 80);
  APage.WriteText(20, AY, AText);
end;

{ ---------------- 水印：对齐 ofdwriter ---------------- }
procedure BuildWatermarkPages;
var WS: TPDFWatermarkStyle;
begin
  P := D.AddPage(ptA4, poPortrait);
  P.SetFont(FONT_NAME, 4);
  P.DrawWatermark('机密');                    { 默认：整页平铺 }
  SectionTitle(P, '1. DrawWatermark —— 默认整页平铺');
  Note(P, 40, '默认样式：-30°、20% 不透明度、整页平铺，水印位于正文顶层。');
  Note(P, 48, '调用：P.DrawWatermark(''机密'')');

  P := D.AddPage(ptA4, poPortrait);
  P.SetFont(FONT_NAME, 4);
  WS := PDFDefaultWatermarkStyle;
  WS.Tile := False;
  WS.FontSize := 28;
  WS.Opacity := 0.15;
  WS.Angle := -35;
  P.DrawWatermark('仅供内部使用', WS);
  SectionTitle(P, '2. DrawWatermark —— 页面居中单个');
  Note(P, 40, 'Tile=False，28mm，-35°，15% 不透明度。');
  Note(P, 48, '调用：P.DrawWatermark(''仅供内部使用'', WS)');

  P := D.AddPage(ptA4, poPortrait);
  P.SetFont(FONT_NAME, 4);
  WS := PDFDefaultWatermarkStyle;
  WS.Tile := False;
  WS.FontSize := 20;
  WS.Opacity := 0.25;
  WS.Angle := 0;
  WS.Color := PDFColor(180, 60, 60);
  P.DrawWatermark('水平水印 0°', WS);
  SectionTitle(P, '3. DrawWatermark —— 0° 水平水印');
  Note(P, 40, 'Angle=0，20mm，25% 不透明度，红色。');
end;

{ ---------------- 线型与图形状态：对齐 fcl-pdf ---------------- }
procedure BuildGraphicsStatePage;
var i: Integer;
begin
  P := D.AddPage(ptA4, poPortrait);
  SectionTitle(P, '4. 线型与图形状态（对齐 fcl-pdf）');
  P.SetFont(FONT_NAME, 4);
  Note(P, 40, 'SetDashPattern / SetLineCapStyle / SetLineJoinStyle / SetMiterLimit');

  P.SetStrokeColor(0, 0, 0);
  P.SetLineWidth(0.6);
  P.SetDashPattern([2, 1], 0);
  P.DrawLine(20, 50, 190, 50);
  P.SetDashPattern([], 0);
  Note(P, 55, '虚线：2mm 实线 + 1mm 间隔，相位 0');

  P.SetLineWidth(2);
  P.SetLineCapStyle(lcButt);   P.DrawLine(20, 70, 60, 70);
  P.SetLineCapStyle(lcRound);  P.DrawLine(80, 70, 120, 70);
  P.SetLineCapStyle(lcSquare); P.DrawLine(140, 70, 180, 70);
  Note(P, 76, '线帽：lcButt / lcRound / lcSquare');

  P.SetLineWidth(1.5);
  P.SetLineJoinStyle(ljMiter); P.SetMiterLimit(10);
  P.DrawPolyline([PDFPoint(20,95), PDFPoint(30,85), PDFPoint(40,95)]);
  P.SetLineJoinStyle(ljRound);
  P.DrawPolyline([PDFPoint(80,95), PDFPoint(90,85), PDFPoint(100,95)]);
  P.SetLineJoinStyle(ljBevel);
  P.DrawPolyline([PDFPoint(140,95), PDFPoint(150,85), PDFPoint(160,95)]);
  Note(P, 102, '线连接：ljMiter / ljRound / ljBevel');

  P.SetLineWidth(0.2);
  P.SetLineCapStyle(lcButt);
  P.SetLineJoinStyle(ljMiter);

  P.PushGraphicsStack;
  P.ConcatMatrix(1, 0, 0, 1, 100, 125);
  P.SetFillColor(200, 220, 240);
  P.DrawRect(0, 0, 40, 20, True, True);
  P.PopGraphicsStack;
  Note(P, 150, 'ConcatMatrix + PushGraphicsStack / PopGraphicsStack');

  P.WriteRawContent('0.8 0.2 0.2 rg 20 160 40 10 re f');
  Note(P, 175, 'WriteRawContent：直接写入 PDF 内容流算子');

  { ClipPath：网格线仅在矩形裁剪区内可见 }
  P.PushGraphicsStack;
  P.ResetPath;
  P.MoveTo(130, 190);
  P.LineTo(190, 190);
  P.LineTo(190, 250);
  P.LineTo(130, 250);
  P.ClosePath;
  P.ClipPath;
  P.SetStrokeColor(180, 0, 0);
  P.SetLineWidth(0.2);
  for i := 0 to 12 do
    P.DrawLine(130, 190 + i*5, 190, 190 + i*5);
  P.PopGraphicsStack;

  { ClipPathEvenOdd：内嵌小矩形被镂空 }
  P.PushGraphicsStack;
  P.ResetPath;
  P.MoveTo(20, 190);   P.LineTo(80, 190);
  P.LineTo(80, 250);   P.LineTo(20, 250);   P.ClosePath;
  P.MoveTo(35, 205);   P.LineTo(65, 205);
  P.LineTo(65, 235);   P.LineTo(35, 235);   P.ClosePath;
  P.ClipPathEvenOdd;
  P.SetStrokeColor(0, 120, 0);
  for i := 0 to 12 do
    P.DrawLine(20, 190 + i*5, 80, 190 + i*5);
  P.PopGraphicsStack;
  Note(P, 262, 'ClipPath / ClipPathEvenOdd：矩形裁剪与偶奇镂空');
end;

{ ---------------- 对象级能力：对齐 fcl-pdf ---------------- }
procedure BuildObjectPage;
var
  FormIdx, AxIdx, RadIdx, PatIdx: Integer;
  i: Integer;
begin
  P := D.AddPage(ptA4, poPortrait);
  SectionTitle(P, '5. 对象级能力（对齐 fcl-pdf）');
  P.SetFont(FONT_NAME, 4);

  FormIdx := D.AddFormXObject(40, 20,
    '0.2 0.4 0.8 rg 0 0 40 20 re f'#10 +
    '1 1 1 rg 5 5 30 10 re f');
  P.DrawForm(FormIdx, 20, 45, 40, 20);
  Note(P, 70, 'AddFormXObject + DrawForm(索引, X, Y, W, H)：缩放绘制');
  P.DrawForm(FormIdx);
  Note(P, 95, 'DrawForm(索引)：按 BBox 原始尺寸绘制');

  AxIdx := D.AddAxialShading(20, 110, 190, 110,
    PDFColor(255,0,0), PDFColor(0,0,255));
  P.PushGraphicsStack;
  P.ResetPath;
  P.MoveTo(20, 100); P.LineTo(190, 100);
  P.LineTo(190, 120); P.LineTo(20, 120); P.ClosePath;
  P.ClipPath;
  P.PaintShading(AxIdx);
  P.PopGraphicsStack;
  Note(P, 125, 'AddAxialShading + PaintShading：红→蓝轴向渐变');

  RadIdx := D.AddRadialShading(105, 155, 5, 105, 155, 40,
    PDFColor(255,255,0), PDFColor(0,0,0));
  P.PushGraphicsStack;
  P.ResetPath;
  P.MoveTo(65, 135); P.LineTo(145, 135);
  P.LineTo(145, 175); P.LineTo(65, 175); P.ClosePath;
  P.ClipPath;
  P.PaintShading(RadIdx);
  P.PopGraphicsStack;
  Note(P, 180, 'AddRadialShading + PaintShading：黄→黑径向渐变');

  PatIdx := D.AddTilingPattern(10, 10, 10, 10,
    '0.95 0.95 0.95 rg 0 0 10 10 re f'#10 +
    '0.2 0.2 0.2 rg 0 0 10 1 re f'#10 +
    '0.2 0.2 0.2 rg 0 0 1 10 re f');
  if P.SetPatternFill(PatIdx) then
    P.WriteRawContent('20 195 60 40 re f');   { 不覆盖图案颜色空间 }
  Note(P, 240, 'AddTilingPattern + SetPatternFill：10mm 网格平铺填充');

  P.AddTextAnnotation(150, 195, 12, 12, '这是文本注释（PDF Annot）');
  for i := 0 to 2 do
    Note(P, 250 + i*7, 'AddTextAnnotation：页面右上角黄色便签注释');
end;

{ ---------------- StartDocument 复用 + DrawPolygon 新参数 ---------------- }
procedure BuildReuseDemo(const AFileName: string);
var Q: TPDFWritePage;
begin
  D.StartDocument;
  Q := D.AddPage(ptA4, poPortrait);
  SectionTitle(Q, '6. StartDocument 复用 —— DrawPolygon(AFill, AStroke)');
  Q.SetFont(FONT_NAME, 4);
  Q.SetLineWidth(0.5);

  Q.SetFillColor(200, 230, 200);
  Q.SetStrokeColor(0, 100, 0);
  Q.DrawPolygon([PDFPoint(20,50), PDFPoint(80,50),
    PDFPoint(80,80), PDFPoint(20,80)], True, True);
  Note(Q, 86, 'DrawPolygon(..., True, True)：填充 + 描边');

  Q.SetFillColor(230, 210, 200);
  Q.SetStrokeColor(140, 60, 0);
  Q.DrawPolygon([PDFPoint(100,50), PDFPoint(160,50),
    PDFPoint(160,80), PDFPoint(100,80)], True, False);
  Note(Q, 86, 'DrawPolygon(..., True, False)：仅填充');

  Q.SetStrokeColor(80, 0, 140);
  Q.DrawPolygon([PDFPoint(20,110), PDFPoint(80,110),
    PDFPoint(80,140), PDFPoint(20,140)], False, True);
  Note(Q, 146, 'DrawPolygon(..., False, True)：仅描边');

  D.SaveToFile(AFileName);
end;

begin
  OutFile := 'samples/pdfwrite_demo.pdf';
  if ParamCount >= 1 then OutFile := ParamStr(1);
  ReuseFile := 'samples/pdfwrite_demo_reuse.pdf';

  D := TPDFDocument.Create(nil);
  try
    D.Title := 'pdfwrite 全功能演示';
    D.Author := 'pdfwrite';
    D.Subject := '对齐 ofdwriter 与 fcl-pdf';
    D.Creator := 'pdfviewer tools/pdfwrite_demo';
    D.AddFont(FONT_NAME, FONT_FILE, True);

    BuildWatermarkPages;
    BuildGraphicsStatePage;
    BuildObjectPage;
    D.SaveToFile(OutFile);
    Writeln('written: ', OutFile, ' (', D.PageCount, ' pages)');

    BuildReuseDemo(ReuseFile);
    Writeln('written: ', ReuseFile, ' (', D.PageCount, ' page)');
  finally
    D.Free;
  end;
end.
