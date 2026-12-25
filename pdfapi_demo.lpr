program pdfapi_demo;

{ =====================================================================
  pdfapi_demo —— PDF 库 API 综合演示（纯 FPC 控制台程序）

  按“写入 → 读取 → 渲染 → 数据导出”顺序展示四层 API：

    1. 写入 API (pdfwrite)
       TPDFDocument.Create / AddFont / Title / AddPage / SaveToFile
       TPDFWritePage.WriteText / DrawLine / DrawRect / DrawEllipse /
       DrawPolygon / DrawTable（含合并单元格）/ DrawChart / DrawWatermark /
       DrawQRCode / DrawBarcode（多码制）/ SetDashPattern /
       PushGraphicsStack / ConcatMatrix / ClipPath
    2. 读取 API (pdfview)
       TPDFReader.LoadFromFile / PageCount / DocTitle / PageDims /
       Page().Objects / LastError
    3. 渲染 API (pdfview)
       TPDFReader.RenderPageToImage（另说明 RenderPage 到画布）
    4. 数据导出 API (pdfwriterdb)
       函数 API：PDFExportDataSet / PDFExportDBGrid
       控件 API：TPDFDBExporter.ExecuteDataSet / Execute

  表格 API 与 OFD 版对齐：
    - TPDFMerge / PDFMerge(Col1,Row1,Col2,Row2)，0 基闭区间
    - DrawTable 带 AMerges 重载；支持按列宽折行、合并区行高分摊、
      网格线跳过合并区内部、表头对齐/粗体、完整状态恢复
    - 参数校验与 OFDDefaultTableStyle 默认值一致

  用法（在 pdfviewer 项目根目录执行）：
    pdfapi_demo.exe [输出目录]
  默认输出目录为 exe 上级目录的 samples。产物：
    api_write.pdf          写入 API 生成的 4 页文档
    api_render_p1.png      渲染 API 从第 1 页（表格专题）生成的 PNG
    api_render_p3.png      渲染 API 从第 3 页（图表）生成的 PNG
    api_render_p4.png      渲染 API 从第 4 页（二维码与条码）生成的 PNG
    api_export_dataset.pdf 函数 API 导出 DataSet
    api_export_grid.pdf    函数 API 导出 DBGrid
    api_export_comp.pdf    控件 API 导出 DataSet
  ===================================================================== }

{$mode objfpc}{$H+}

uses
  Interfaces, Classes, SysUtils, DB, DBGrids, BufDataset,
  fpimage, fpwritepng, fpbarcode,
  pdfwrite, pdfview, pdfwriterdb;

const
  FONT_FILE = 'C:\Windows\Fonts\simkai.ttf';
  FONT_NAME = 'ApiKai';

var
  OutDir: string;

function OutPath(const AName: string): string;
begin
  Result := OutDir + AName;
end;

procedure Head(const S: string);
begin
  Writeln;
  Writeln('==== ', S, ' ====');
end;

{ ---------------- 1. 写入 API ---------------- }
function DemoWrite: string;
var
  D: TPDFDocument;
  P: TPDFWritePage;
  WS: TPDFWatermarkStyle;
  TS: TPDFTableStyle;
  CS: TPDFChartStyle;
  Y: Double;
  k: Integer;
  cats: array[0..3] of string;
  vals: array[0..3] of Double;
  fn: string;
begin
  Result := OutPath('api_write.pdf');
  fn := Result;
  Head('1. 写入 API (pdfwrite)');

  D := TPDFDocument.Create(nil);
  try
    D.Title := 'PDF API 综合演示';
    D.Author := 'pdfapi_demo';
    D.Subject := '写入 / 读取 / 渲染 / 数据导出 / 复杂表格';
    D.AddFont(FONT_NAME, FONT_FILE, True);
    Writeln('  TPDFDocument.Create / AddFont / Title');

    { ============ 第 1 页：复杂表格专题 ============ }
    P := D.AddPage(ptA4, poPortrait);
    Writeln('  AddPage(ptA4) -> 第 1 页：复杂表格');

    { 水印沿用当前字体，须先 SetFont 再画；始终位于页面最顶层，用 Opacity 控制透明度 }
    P.SetFont(FONT_NAME, 7, True);
    WS := PDFDefaultWatermarkStyle;
    WS.Tile := False;
    WS.FontSize := 26;
    WS.Opacity := 0.12;
    P.DrawWatermark('API 示例', WS);

    P.SetFont(FONT_NAME, 7, True);
    P.SetFillColor(20, 40, 90);
    P.WriteText(20, 20, '复杂表格 API 演示');
    P.SetFont(FONT_NAME, 4);
    P.SetFillColor(70, 70, 70);
    P.WriteText(20, 27, '跨列 / 跨行 / 混合合并、按列宽折行、自适应行高、表头对齐与粗体');

    { 文字颜色：DrawTable 默认沿用进入时的填充色（与 OFD 行为一致） }
    P.SetFillColor(40, 40, 40);
    Y := 34;

    { ---- 表 1：多级表头 —— 跨列合并 + 跨行合并 ---- }
    TS := PDFDefaultTableStyle;
    TS.HeaderFill := pdfwrite.PDFColor(222, 235, 250);
    TS.HeaderTitleFill := pdfwrite.PDFColor(168, 198, 230);   { 标题行深一阶，第 2/3 行同色 }
    TS.HeaderAlign := taCenter;
    TS.Align := taCenter;
    TS.HeaderRows := 3;   { 标题行 + 北区/南区/总计 + Q1/Q2 均为表头 }
    Y := P.DrawTable(20, Y, 5,
      [30, 30, 30, 30, 30], [8, 7, 7, 7, 7],
      ['2026 年上半年销售报表', '', '', '', '',
       '北区', '', '南区', '', '总计',
       'Q1', 'Q2', 'Q1', 'Q2', '',
       '120', '135', '98', '110', '463',
       '145', '160', '122', '130', '557'],
      TS,
      [PDFMerge(0,0,4,0),  { 标题跨 5 列 }
       PDFMerge(0,1,1,1),  { 北区跨 2 列 }
       PDFMerge(2,1,3,1),  { 南区跨 2 列 }
       PDFMerge(4,1,4,2)]); { 总计跨 2 行 }
    Writeln('  DrawTable 表 1：多级表头 + 跨列/跨行合并');
    Y := Y + 8;

    { ---- 表 2：跨行合并 —— 部门 / 小组层次 ---- }
    TS := PDFDefaultTableStyle;
    TS.HeaderFill := pdfwrite.PDFColor(230, 242, 225);
    TS.HeaderAlign := taCenter;
    TS.Align := taLeft;
    Y := P.DrawTable(20, Y, 4,
      [38, 38, 38, 36], [7, 7, 7, 7, 7],
      ['部门', '小组', '姓名', '职责',
       '研发中心', '一组', '张伟', '架构',
       '', '', '李娜', '开发',
       '', '二组', '王强', '测试',
       '', '', '赵敏', '文档'],
      TS,
      [PDFMerge(0,1,0,4),  { 部门跨 4 行 }
       PDFMerge(1,1,1,2),  { 一组跨 2 行 }
       PDFMerge(1,3,1,4)]); { 二组跨 2 行 }
    Writeln('  DrawTable 表 2：跨行合并（层次结构）');
    Y := Y + 8;

    { ---- 表 3：混合合并 + 长文本折行 + 行高自适应 ---- }
    TS := PDFDefaultTableStyle;
    TS.HeaderFill := pdfwrite.PDFColor(250, 238, 220);
    TS.HeaderTitleFill := pdfwrite.PDFColor(244, 222, 188);   { 一级表头深一阶，二级表头同浅色 }
    TS.HeaderAlign := taCenter;
    TS.Align := taLeft;
    TS.Padding := 2;
    TS.HeaderRows := 2;   { 项目/季度预算/状态 + 名称/类别/Q1/Q2 两级表头 }
    Y := P.DrawTable(20, Y, 5,
      [50, 25, 25, 25, 25], [7, 7, 7, 7, 7],
      ['项目', '', '季度预算', '', '状态',
       '名称', '类别', 'Q1', 'Q2', '',
       '官网改版：首页、产品页与后台管理系统整体重构，分两期交付',
       'Web', '30', '25', '进行中',
       '移动端 App', 'App', '45', '40', '已完成',
       '合计', '—', '75', '65', ''],
      TS,
      [PDFMerge(0,0,1,0),
       PDFMerge(2,0,3,0),
       PDFMerge(4,0,4,1)]);
    Writeln('  DrawTable 表 3：混合合并 + 长文本按列宽折行 + 行高自适应');
    Y := Y + 8;

    { ---- 表 4：右对齐 + 仅外框（无内网格） ---- }
    TS := PDFDefaultTableStyle;
    TS.DrawGrid := False;
    TS.DrawBorder := True;
    TS.HeaderAlign := taCenter;
    TS.Align := taRight;
    Y := P.DrawTable(20, Y, 4,
      [40, 36, 36, 38], [7, 7, 7, 7],
      ['月份', '收入', '支出', '利润',
       '1 月', '120.5', '80.2', '40.3',
       '2 月', '135.8', '92.1', '43.7',
       '合计', '256.3', '172.3', '84.0'],
      TS);
    Writeln('  DrawTable 表 4：右对齐 + 仅外框样式');

    { ============ 第 2 页：绘图 API ============ }
    P := D.AddPage(ptA4, poPortrait);
    Writeln('  AddPage(ptA4) -> 第 2 页：绘图 API');
    P.SetFont(FONT_NAME, 7, True);
    P.SetFillColor(20, 40, 90);
    P.WriteText(20, 20, '绘图与图形状态 API');
    P.SetFont(FONT_NAME, 4);
    P.SetFillColor(70, 70, 70);
    P.WriteText(20, 27, '基本图元 / 虚线 / 图形状态栈 / 变换矩阵 / 裁剪路径');

    { 基本图元 }
    P.SetStrokeColor(180, 0, 0);
    P.SetLineWidth(0.6);
    P.DrawLine(20, 40, 190, 40);
    P.SetFillColor(40, 120, 200);
    P.DrawRect(20, 48, 45, 22, True, True);
    P.SetFillColor(220, 180, 40);
    P.DrawEllipse(75, 48, 40, 22, True, True);
    P.SetFillColor(60, 180, 60);
    P.DrawPolygon([PDFPoint(135, 70), PDFPoint(165, 70),
      PDFPoint(150, 48)], True, True);
    Writeln('  DrawLine / DrawRect / DrawEllipse / DrawPolygon');

    { 虚线与线帽 / 线连接 }
    P.SetStrokeColor(200, 40, 40);
    P.SetLineWidth(1.2);
    P.SetDashPattern([5, 2], 0);
    P.SetLineCapStyle(lcRound);
    P.SetLineJoinStyle(ljRound);
    P.DrawLine(20, 82, 190, 82);
    P.SetDashPattern([], 0);
    P.SetLineWidth(0.2);
    Writeln('  SetDashPattern / SetLineCapStyle / SetLineJoinStyle');

    { 图形状态栈 + 变换矩阵：旋转矩形 }
    P.PushGraphicsStack;
    P.ConcatMatrix(0.94, -0.34, 0.34, 0.94, 90, 112);
    P.SetFillColor(120, 80, 190);
    P.DrawRect(-20, -12, 40, 24, True, True);
    P.PopGraphicsStack;
    P.SetFont(FONT_NAME, 4);
    P.SetFillColor(70, 70, 70);
    P.WriteText(20, 132, 'PushGraphicsStack / ConcatMatrix（旋转 20°）/ PopGraphicsStack');
    Writeln('  PushGraphicsStack / ConcatMatrix / PopGraphicsStack');

    { 裁剪路径：先以状态式路径定义矩形，再裁剪；ClipPath 只识别 MoveTo/LineTo 路径 }
    P.PushGraphicsStack;
    P.ResetPath;
    P.MoveTo(20, 142);
    P.LineTo(80, 142);
    P.LineTo(80, 187);
    P.LineTo(20, 187);
    P.ClosePath;
    P.ClipPath;
    P.SetStrokeColor(0, 120, 180);
    P.SetLineWidth(1);
    for k := 0 to 8 do
      P.DrawLine(20, 143 + k * 5, 80, 143 + k * 5);
    P.PopGraphicsStack;
    P.SetFont(FONT_NAME, 4);
    P.SetFillColor(70, 70, 70);
    P.WriteText(90, 165, 'ClipPath：仅矩形裁剪区内显示条纹');
    Writeln('  ClipPath / ResetPath（裁剪路径）');

    { 原始内容流：直接写 PDF 算子 }
    P.WriteRawContent('q 1 0 0 RG 2 w 20 205 m 190 205 l S Q');
    P.SetFont(FONT_NAME, 4);
    P.SetFillColor(70, 70, 70);
    P.WriteText(20, 215, 'WriteRawContent：直接写入 PDF 内容流');
    Writeln('  WriteRawContent');

    { ============ 第 3 页：图表 API ============ }
    P := D.AddPage(ptA4, poPortrait);
    Writeln('  AddPage(ptA4) -> 第 3 页：图表 API');
    P.SetFont(FONT_NAME, 7, True);
    P.SetFillColor(20, 40, 90);
    P.WriteText(20, 20, '图表 API');
    P.SetFont(FONT_NAME, 4);
    P.SetFillColor(70, 70, 70);
    P.WriteText(20, 27, '柱状图 / 折线图 / 饼图');

    cats[0] := 'Q1'; cats[1] := 'Q2'; cats[2] := 'Q3'; cats[3] := 'Q4';
    vals[0] := 120; vals[1] := 200; vals[2] := 150; vals[3] := 280;

    CS := PDFDefaultChartStyle;
    CS.ChartTitle := '季度销售（柱状图）';
    CS.SeriesName := '销售额';
    CS.ShowValueLabels := True;
    P.DrawChart(20, 36, 170, 62, ckBar, cats, vals, CS);

    CS.ChartTitle := '季度销售（折线图）';
    CS.BarColor := pdfwrite.PDFColor(220, 90, 70);
    P.DrawChart(20, 108, 170, 62, ckLine, cats, vals, CS);

    CS.ChartTitle := '季度占比（饼图）';
    CS.BarColor := pdfwrite.PDFColor(70, 150, 110);
    P.DrawChart(20, 180, 170, 62, ckPie, cats, vals, CS);
    Writeln('  DrawChart(ckBar / ckLine / ckPie)');

    { ============ 第 4 页：二维码与条形码 API ============ }
    P := D.AddPage(ptA4, poPortrait);
    Writeln('  AddPage(ptA4) -> 第 4 页：二维码与条形码');
    P.SetFont(FONT_NAME, 7, True);
    P.SetFillColor(20, 40, 90);
    P.WriteText(20, 20, '二维码与条形码 API');
    P.SetFont(FONT_NAME, 4);
    P.SetFillColor(70, 70, 70);
    P.WriteText(20, 27, 'DrawQRCode（字符串 / Int64）/ DrawBarcode（多码制 + 底部文字）');

    { ---- 二维码 ---- }
    P.SetFont(FONT_NAME, 5, True);
    P.SetFillColor(20, 40, 90);
    P.WriteText(20, 38, '二维码 QR Code');

    P.SetFillColor(30, 30, 30);
    P.SetFont(FONT_NAME, 4);
    P.DrawQRCode(20, 44, 40, 'https://example.com/pdfwrite');
    P.DrawQRCode(72, 44, 40, 20261220);                       { Int64 重载 }
    P.DrawQRCode(124, 44, 40, 'PDF API 综合演示 · 二维码 2026'); { UTF-8 中文 }
    P.SetFont(FONT_NAME, 3.5);
    P.SetFillColor(90, 90, 90);
    P.WriteText(20, 87, 'URL 文本');
    P.WriteText(72, 87, 'Int64 数字重载');
    P.WriteText(124, 87, 'UTF-8 中文内容');
    Writeln('  DrawQRCode：文本 / Int64 重载 / UTF-8 中文');

    { ---- 条形码 ---- }
    P.SetFont(FONT_NAME, 5, True);
    P.SetFillColor(20, 40, 90);
    P.WriteText(20, 100, '条形码 Barcode');

    P.SetFont(FONT_NAME, 4);
    P.SetFillColor(0, 0, 0);
    P.DrawBarcode(20, 108, 78, 20, 'PDF-API-2026', be128B, True);
    P.DrawBarcode(110, 108, 78, 20, '123456789012', be128C, True);
    P.SetFont(FONT_NAME, 3.5);
    P.SetFillColor(90, 90, 90);
    P.WriteText(20, 137, 'Code 128-B（字母 + 数字）');
    P.WriteText(110, 137, 'Code 128-C（纯数字，密度更高）');

    P.SetFont(FONT_NAME, 4);
    P.SetFillColor(0, 0, 0);
    P.DrawBarcode(20, 148, 78, 20, '6901234567892', beEAN13, True);
    P.DrawBarcode(110, 148, 78, 20, 'CODE39DEMO', be39, True);
    P.SetFont(FONT_NAME, 3.5);
    P.SetFillColor(90, 90, 90);
    P.WriteText(20, 177, 'EAN-13（13 位商品条码）');
    P.WriteText(110, 177, 'Code 39（大写字母与数字）');

    P.SetFont(FONT_NAME, 4);
    P.SetFillColor(0, 0, 0);
    P.DrawBarcode(20, 188, 78, 20, 'CODE93', be93, True);
    P.DrawBarcode(110, 188, 78, 20, Int64(20261220), be128C, True); { Int64 重载 }
    P.SetFont(FONT_NAME, 3.5);
    P.SetFillColor(90, 90, 90);
    P.WriteText(20, 217, 'Code 93');
    P.WriteText(110, 217, 'DrawBarcode 的 Int64 重载（Code 128-C）');

    P.SetFont(FONT_NAME, 3.5);
    P.SetFillColor(110, 110, 110);
    P.WriteText(20, 234,
      '二维码与条码在 pdfwrite 内部由 fpimgqrcode / fpimgbarcode 生成 PNG 位图后嵌入 PDF。');
    Writeln('  DrawBarcode：be128B / be128C / beEAN13 / be39 / be93 / Int64 重载');

    D.SaveToFile(fn);
    Writeln('  SaveToFile -> ', fn);
  finally
    D.Free;
  end;
end;

{ ---------------- 2. 读取 API ---------------- }
procedure DemoRead(const AFileName: string);
var
  R: TPDFReader;
  w, h: Double;
  i: Integer;
begin
  Head('2. 读取 API (pdfview / TPDFReader)');
  R := TPDFReader.Create;
  try
    R.LoadFromFile(AFileName);
    Writeln('  LoadFromFile / FileName = ', R.FileName);
    Writeln('  PageCount = ', R.PageCount);
    Writeln('  DocTitle  = ', R.DocTitle);
    for i := 0 to R.PageCount - 1 do
    begin
      R.PageDims(i, w, h);
      Writeln('  PageDims(', i, ') = ', FormatFloat('0.##', w), ' x ',
        FormatFloat('0.##', h), ' pt; Objects = ', R.Page(i).Objects.Count);
    end;
    Writeln('  LastError = ', R.LastError);
  finally
    R.Free;
  end;
end;

{ ---------------- 3. 渲染 API ---------------- }
procedure RenderOne(const AFileName, AOutName: string; APage: Integer);
var
  R: TPDFReader;
  img: TFPMemoryImage;
  wr: TFPWriterPNG;
begin
  R := TPDFReader.Create;
  try
    R.LoadFromFile(AFileName);
    img := R.RenderPageToImage(APage, 1000, 1414);
    try
      wr := TFPWriterPNG.Create;
      try
        img.SaveToFile(AOutName, wr);
        Writeln('  RenderPageToImage(', APage, ', 1000, 1414) -> ', AOutName);
      finally
        wr.Free;
      end;
    finally
      img.Free;
    end;
  finally
    R.Free;
  end;
end;

procedure DemoRender(const AFileName: string);
begin
  Head('3. 渲染 API (pdfview / RenderPageToImage)');
  RenderOne(AFileName, OutPath('api_render_p1.png'), 0);
  RenderOne(AFileName, OutPath('api_render_p3.png'), 2);
  RenderOne(AFileName, OutPath('api_render_p4.png'), 3);
  Writeln('  RenderPage(ACanvas, page, pxPerPt, ox, oy) 可渲染到任意 TFPCustomCanvas');
end;

{ ---------------- 4. 数据导出 API ---------------- }
procedure DemoDataExport;
var
  DS: TBufDataset;
  Src: TDataSource;
  Grid: TDBGrid;
  St: TPDFDBExportStyle;
  Exp: TPDFDBExporter;
  i, n: Integer;
  names: array[0..3] of string = ('张伟', '李娜', '王强', '赵敏');
begin
  Head('4. 数据导出 API (pdfwriterdb)');

  DS := TBufDataset.Create(nil);
  DS.FieldDefs.Add('工号', ftInteger, 0, False);
  DS.FieldDefs.Add('姓名', ftString, 20, False);
  DS.FieldDefs.Add('部门', ftString, 20, False);
  DS.CreateDataSet;
  DS.Open;
  for i := 1 to 12 do
  begin
    DS.Append;
    DS.FieldByName('工号').AsInteger := 1000 + i;
    DS.FieldByName('姓名').AsString := names[i mod Length(names)] + IntToStr(i);
    DS.FieldByName('部门').AsString := '部门' + IntToStr((i mod 3) + 1);
    DS.Post;
  end;
  DS.First;
  Writeln('  TBufDataset.CreateDataSet / 12 行示例数据');

  Src := TDataSource.Create(nil);
  Src.DataSet := DS;
  Grid := TDBGrid.Create(nil);
  Grid.DataSource := Src;
  Grid.Columns.Add.FieldName := '工号';
  Grid.Columns[0].Title.Caption := '员工编号';
  Grid.Columns[0].Width := 90;
  Grid.Columns.Add.FieldName := '姓名';
  Grid.Columns[1].Title.Caption := '姓名';
  Grid.Columns[1].Width := 110;
  Grid.Columns.Add.FieldName := '部门';
  Grid.Columns[2].Title.Caption := '所属部门';
  Grid.Columns[2].Width := 100;
  Grid.Columns[2].Visible := False;  { 演示仅导出可见列 }

  try
    St := PDFDefaultDBExportStyle;
    St.Title := '函数 API - DataSet';
    St.MaxRowsPerPage := 6;
    n := PDFExportDataSet(DS, OutPath('api_export_dataset.pdf'), St);
    Writeln('  PDFExportDataSet -> ', n, ' pages');

    St.Title := '函数 API - DBGrid（可见列）';
    n := PDFExportDBGrid(Grid, OutPath('api_export_grid.pdf'), St);
    Writeln('  PDFExportDBGrid -> ', n, ' pages');

    Exp := TPDFDBExporter.Create(nil);
    try
      Exp.DataSet := DS;
      Exp.Title := '控件 API - ExecuteDataSet';
      Exp.MaxRowsPerPage := 6;
      Exp.FileName := OutPath('api_export_comp.pdf');
      n := Exp.ExecuteDataSet;
      Writeln('  TPDFDBExporter.ExecuteDataSet -> ', n, ' pages');
    finally
      Exp.Free;
    end;
  finally
    Grid.Free;
    Src.Free;
    DS.Free;
  end;
end;

begin
  if ParamCount > 0 then
    OutDir := IncludeTrailingPathDelimiter(ExpandFileName(ParamStr(1)))
  else
    { 默认输出到 exe 上级目录的 samples，避免从 tools 目录运行时
      误生成到 tools\samples }
    OutDir := IncludeTrailingPathDelimiter(
      ExpandFileName(ExtractFilePath(ParamStr(0)) + '..\samples'));
  ForceDirectories(OutDir);
  Writeln('PDF API 综合演示');
  Writeln('输出目录: ', OutDir);

  DemoRead(DemoWrite);
  DemoRender(OutPath('api_write.pdf'));
  DemoDataExport;

  Writeln;
  Writeln('完成。产物：api_write.pdf（4 页）/ api_render_p1,p3,p4.png / api_export_*.pdf');
end.
