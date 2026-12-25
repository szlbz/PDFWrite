unit pdfwrite;

{ =====================================================================

Local modifications by Qiufeng(QQ: 315795176),
2026-12-23. Upstream original copyright stays with its respective authors.
 

  PDFWriter —— PDF 文档（ISO 32000-1 / PDF 1.4~1.7）生成 API，纯 FPC 实现

  参照 ofdwriter 的调用风格：

    var
      D: TPDFDocument;
      P: TPDFWritePage;
    begin
      D := TPDFDocument.Create(nil);
      try
        D.Title := '示例文档';
        P := D.AddPage(ptA4, poPortrait);
        P.SetFont('SimSun', 6);
        P.SetFillColor(20, 40, 90);
        P.WriteText(20, 30, 'PDF 生成 API 示例');
        P.SetStrokeColor(128, 0, 0);
        P.SetLineWidth(0.3);
        P.DrawLine(20, 35, 190, 35);
        P.DrawRect(20, 45, 80, 30, True, True);
        D.SaveToFile('out.pdf');
      finally
        D.Free;
      end;
    end;

  约定：
    * 坐标单位毫米，原点在页面左上角，X 向右、Y 向下（内部转换为 PDF
      左下原点 + 点单位 72/25.4）；
    * 文本 WriteText 的 (X, Y) 为基线起点；
    * 所有字符串按 UTF-8 处理；
    * 纯 FPC：仅依赖 SysUtils / Classes / Math / zlib / fcl-image /
      fpbarcode / pdfsubset，不依赖 LCL / fcl-pdf，可用于纯 FPC 工程；
    * 字体：为标准 14 字体生成 Type1 字典；嵌入 TTF 时生成
      Type0 / CIDFontType2 / Identity-H / FontFile2 + ToUnicode CMap，
      中文等 Unicode 文本可正确显示与复制。
  ===================================================================== }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math, fpbarcode, pdfsubset;

const
  PDF_A4_WIDTH  = 210.0;
  PDF_A4_HEIGHT = 297.0;

type
  EPDFWriterError = class(Exception);

  TPDFRGB = record
    R, G, B: Byte;
  end;

  TPDFPoint = record
    X, Y: Double;
  end;

  { 虚线线型：与 fppdf 的 TDashArray 对应，元素为 mm 长度 }
  TPDFDashArray = array of Double;

  { 线帽 / 线连接样式：对应 PDF J / d 参数 }
  TPDFLineCapStyle = (lcButt, lcRound, lcSquare);
  TPDFLineJoinStyle = (ljMiter, ljRound, ljBevel);

  { 文字水印样式；用 PDFDefaultWatermarkStyle 取得默认值后按需修改 }
  TPDFWatermarkStyle = record
    FontSize: Double;            // 字号（mm）
    Color: TPDFRGB;              // 水印颜色
    Opacity: Double;             // 不透明度 0~1（ExtGState /ca /CA）
    Angle: Double;               // 旋转角度（度），默认 -30 向右上倾斜
    Tile: Boolean;               // True：整页平铺；False：页面居中单个
    SpacingX: Double;            // 平铺水平间距（mm），0 表示自动
    SpacingY: Double;            // 平铺垂直间距（mm），0 表示自动
  end;

  { 额外 PDF 对象：表单 XObject / 渐变阴影 / 平铺图案 / 文本注释 }
  TPDFExtraObjectKind = (eoForm, eoAxialShading, eoRadialShading,
    eoTilingPattern, eoTextAnnotation);

  TPDFExtraObject = class
  public
    Kind: TPDFExtraObjectKind;
    Data: RawByteString;         // 完整对象体（字典 + 可选 stream）
    ObjNum: Integer;
    WidthMM, HeightMM: Double;   // Form / Pattern 的 BBox 尺寸
    constructor Create;
  end;

  TPDFPaperType = (ptA0, ptA1, ptA2, ptA3, ptA4, ptA5, ptA6,
    ptB0, ptB1, ptB2, ptB3, ptB4, ptB5, ptB6, ptLetter, ptLegal);
  TPDFPageOrientation = (poPortrait, poLandscape);

  TPDFTableAlign = (taLeft, taCenter, taRight);
  TPDFStringArray = array of string;   { 表格单元格折行结果 }

  TPDFChartKind = (ckBar, ckLine, ckPie);

  TPDFTableStyle = record
    DrawBorder, DrawGrid: Boolean;
    LineWidth: Double;
    LineColor: TPDFRGB;
    TextColor: TPDFRGB;     // 单元格文字颜色
    HeaderFill: TPDFRGB;
    HeaderTitleFill: TPDFRGB;   // 表头首行（标题行）背景色；默认同 HeaderFill
    FillHeader: Boolean;
    HeaderRows: Integer;    // 表头行数（默认 1）；前 N 行应用 HeaderFill/HeaderBold/HeaderAlign
    HeaderBold: Boolean;
    Padding: Double;
    Align: TPDFTableAlign;
    HeaderAlign: TPDFTableAlign;
  end;

  TPDFMerge = record
    Col1, Row1, Col2, Row2: Integer;
  end;

  TPDFChartStyle = record
    ChartTitle: string;
    SeriesName: string;
    ShowLegend: Boolean;
    ShowGrid: Boolean;
    ShowValueLabels: Boolean;
    BarColor: TPDFRGB;
    GridColor: TPDFRGB;
    AxisColor: TPDFRGB;
    TextColor: TPDFRGB;
    LineWidth: Double;
    LabelSize: Double;
    BarGapRatio: Double;
  end;

  TPathOpKind = (poMove, poLine, poCubic, poQuad, poArc, poClose);

  TPathOp = record
    Kind: TPathOpKind;
    P1, P2, P3: TPDFPoint;
    RX, RY, A0, Sweep: Double;
  end;
  TPathOps = array of TPathOp;

  TPDFDocument = class;
  TPDFWritePage = class;

  { 字体资源 }
  TPDFFontItem = class
  public
    Name: string;           // PDF BaseFont 名（ASCII）
    FamilyName: string;     // SetFont 匹配名
    SourceFile: string;
    Data: RawByteString;    // 嵌入的原始字体字节
    Subset: Boolean;
    UsedCPs: TStringList;   // 去重后的码点（十进制字符串）
    ObjNum: Integer;
    DescObjNum: Integer;
    FileObjNum: Integer;
    ToUnicodeObjNum: Integer;
    ExtraObjNum: Integer;   // CIDFontType2 对象号
    IsStandard: Boolean;    // 标准 14 字体
    Bold, Italic: Boolean;
    GIDMap: TStringList;    // 码点(十进制) -> 子集 GID(十进制)，保存时填充
    constructor Create;
    destructor Destroy; override;
    procedure MarkUsedText(const AText: string);
    procedure MarkUsedCodepoint(ACodePoint: LongWord);
  end;

  { 图片资源 }
  TPDFImageItem = class
  public
    SourceFile: string;
    Ext: string;
    Data: RawByteString;
    WidthPx, HeightPx: Integer;
    ColorSpace: string;     // DeviceRGB / DeviceGray
    Bits: Integer;
    Filter: string;         // DCTDecode / FlateDecode
    ObjNum: Integer;
    SMaskObjNum: Integer;
  end;

  TPDFImages = class
  private
    FDocument: TPDFDocument;
    FList: TList;
    function GetCount: Integer;
    function GetItem(AIndex: Integer): TPDFImageItem;
  public
    constructor Create(ADocument: TPDFDocument);
    destructor Destroy; override;
    function AddFromFile(const AFileName: string): Integer;
    function AddFromPngBytes(const AData: RawByteString): Integer;
    property Count: Integer read GetCount;
    property Items[AIndex: Integer]: TPDFImageItem read GetItem; default;
  end;

  TPDFPages = class
  private
    FDocument: TPDFDocument;
    FList: TList;
    function GetCount: Integer;
    function GetItem(AIndex: Integer): TPDFWritePage;
  public
    constructor Create(ADocument: TPDFDocument);
    destructor Destroy; override;
    function AddPage: TPDFWritePage; overload;
    function AddPage(AWidthMM, AHeightMM: Double): TPDFWritePage; overload;
    function AddPage(APaper: TPDFPaperType;
      AOrientation: TPDFPageOrientation = poPortrait): TPDFWritePage; overload;
    property Count: Integer read GetCount;
    property Items[AIndex: Integer]: TPDFWritePage read GetItem; default;
  end;

  { 一页 PDF 内容。绘图状态（颜色/线宽/字体）在当前页内保持 }
  TPDFWritePage = class
  private
    FDocument: TPDFDocument;
    FWidth, FHeight: Double;    // mm
    FContent: TStringList;      // PDF 内容流算子（mm 坐标）
    FTopContent: TStringList;   // 顶层内容（水印）：保存时追加到正文之后
    FStrokeColor, FFillColor: TPDFRGB;
    FLineWidth: Double;         // mm
    FFontIndex: Integer;
    FFontSize: Double;          // mm
    FFontBold, FFontItalic: Boolean;
    FPathOps: TPathOps;
    FPathCur, FPathStart: TPDFPoint;
    FPathHasCur: Boolean;
    FContentObjNum: Integer;
    FPageObjNum: Integer;
    FAnnotObjNums: TStringList;
    FWaterStates: TStringList;   // 'ExtGState对象号=不透明度'
    procedure Emit(const S: string);
    procedure EmitTop(const S: string);
    procedure EmitPendingPath(AFill, AStroke, AEvenOdd: Boolean);
    function CurFontName: string;
    function GetWaterState(AValue: Double): Integer;
  public
    constructor Create(ADocument: TPDFDocument; AWidthMM, AHeightMM: Double);
    destructor Destroy; override;
    property Document: TPDFDocument read FDocument;
    property Width: Double read FWidth;
    property Height: Double read FHeight;

    { 绘图状态 }
    procedure SetFont(AFontIndex: Integer; ASize: Double;
      ABold: Boolean = False; AItalic: Boolean = False); overload;
    procedure SetFont(const AFamilyName: string; ASize: Double;
      ABold: Boolean = False; AItalic: Boolean = False); overload;
    procedure SetStrokeColor(R, G, B: Byte); overload;
    procedure SetStrokeColor(const AColor: TPDFRGB); overload;
    procedure SetFillColor(R, G, B: Byte); overload;
    procedure SetFillColor(const AColor: TPDFRGB); overload;
    procedure SetLineWidth(AWidthMM: Double);

    { 文本：(X, Y) 为基线起点，颜色取当前填充色 }
    procedure WriteText(X, Y: Double; const AText: string);
    { 返回文本宽度（mm），可用于右对齐 }
    function TextWidth(const AText: string): Double;

    { 基本图元 }
    procedure DrawLine(X1, Y1, X2, Y2: Double);
    procedure DrawRect(X, Y, W, H: Double; AFill: Boolean = False;
      AStroke: Boolean = True);
    procedure DrawRoundedRect(X, Y, W, H, ARadius: Double;
      AFill: Boolean = False; AStroke: Boolean = True);
    procedure DrawEllipse(X, Y, W, H: Double; AFill: Boolean = False;
      AStroke: Boolean = True);
    procedure DrawCircle(CX, CY, R: Double; AFill: Boolean = False;
      AStroke: Boolean = True);
    procedure DrawPolyline(const APoints: array of TPDFPoint);
    procedure DrawPolygon(const APoints: array of TPDFPoint;
      AFill: Boolean = True; AStroke: Boolean = True);
    procedure DrawPath(const APathData: string; AFill: Boolean = False;
      AStroke: Boolean = True);

    { 状态式路径 }
    procedure ResetPath;
    procedure MoveTo(X, Y: Double); overload;
    procedure MoveTo(const APos: TPDFPoint); overload;
    procedure LineTo(X, Y: Double); overload;
    procedure LineTo(const APos: TPDFPoint); overload;
    procedure CubicCurveTo(X1, Y1, X2, Y2, XTo, YTo: Double); overload;
    procedure CubicCurveTo(const ACtrl1, ACtrl2, ATo: TPDFPoint); overload;
    procedure CubicCurveToV(X2, Y2, XTo, YTo: Double); overload;
    procedure CubicCurveToV(const ACtrl2, ATo: TPDFPoint); overload;
    procedure CubicCurveToY(X1, Y1, XTo, YTo: Double); overload;
    procedure CubicCurveToY(const ACtrl1, ATo: TPDFPoint); overload;
    procedure ClosePath;
    procedure ClosePathStroke;
    procedure StrokePath;
    procedure FillPath;
    procedure FillEvenOddPath;
    procedure FillStrokePath;
    procedure FillEvenOddStrokePath;

    { 图片 }
    procedure DrawImage(X, Y, W, H: Double; AImageIndex: Integer); overload;
    procedure DrawImage(X, Y, W, H: Double; const AFileName: string); overload;

    { 二维码 / 条形码 }
    procedure DrawQRCode(X, Y, Size: Double; const AText: string); overload;
    procedure DrawQRCode(X, Y, Size: Double; ANumber: Int64); overload;
    function DrawBarcode(X, Y, W, H: Double; const AText: string;
      AEncoding: TBarcodeEncoding = be128B; AShowText: Boolean = False): Double;
    function DrawBarcode(X, Y, W, H: Double; ANumber: Int64;
      AEncoding: TBarcodeEncoding = be128B; AShowText: Boolean = False): Double;

    { 表格 / 图表 }
    function WrapToWidth(const AText: string; AMaxW: Double): TPDFStringArray;
    function DrawTable(X, Y: Double; AColCount: Integer;
      const AColWidths, ARowHeights: array of Double;
      const ACells: array of string;
      const AStyle: TPDFTableStyle): Double; overload;
    function DrawTable(X, Y: Double; AColCount: Integer;
      const AColWidths, ARowHeights: array of Double;
      const ACells: array of string;
      const AStyle: TPDFTableStyle;
      const AMerges: array of TPDFMerge): Double; overload;
    function DrawChart(X, Y, W, H: Double; AKind: TPDFChartKind;
      const ACategories: array of string; const AValues: array of Double;
      const AStyle: TPDFChartStyle): Double;

    { 线型与图形状态（对齐 fcl-pdf TPDFPage） }
    procedure SetDashPattern(const APattern: array of Double; APhase: Double);
    procedure SetLineCapStyle(AStyle: TPDFLineCapStyle);
    procedure SetLineJoinStyle(AStyle: TPDFLineJoinStyle);
    procedure SetMiterLimit(AMiterLimit: Double);
    procedure ClipPath;
    procedure ClipPathEvenOdd;
    procedure PushGraphicsStack;
    procedure PopGraphicsStack;
    procedure ConcatMatrix(A, B, C, D, E, F: Double);
    procedure WriteRawContent(const AContent: string);

    { 文字水印：始终绘制在页面最顶层，透明度由 Opacity（ExtGState /ca）控制，
      可在绘制正文之前或之后调用，不影响正文内容与绘图状态 }
    procedure DrawWatermark(const AText: string;
      const AStyle: TPDFWatermarkStyle); overload;
    procedure DrawWatermark(const AText: string); overload;

    { 对象级能力（对齐 fcl-pdf）：表单 / 阴影 / 图案 / 注释 }
    procedure DrawForm(AIndex: Integer); overload;
    procedure DrawForm(AIndex: Integer; X, Y, W, H: Double); overload;
    procedure PaintShading(AIndex: Integer);
    function SetPatternFill(AIndex: Integer): Boolean;
    function AddTextAnnotation(X, Y, W, H: Double;
      const AContents: string): Integer;
  end;

  TPDFDocument = class(TComponent)
  private
    FPages: TPDFPages;
    FImages: TPDFImages;
    FFonts: TList;
    FTitle, FAuthor, FSubject, FKeywords, FCreator: string;
    FNextObjNum: Integer;
    FObjects: TStringList;        // 对象号(字符串) -> 对象内容（二进制安全）
    FExtraObjects: TList;         // TPDFExtraObject：表单/阴影/图案/注释
    function GetPageCount: Integer;
    function AllocObjNum: Integer;
    function FindFontIndexByName(const AName: string): Integer;
    function RegisterStandardFonts: Integer;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure StartDocument;
    function AddFont(const AName: string; const AFontFile: string = '';
      ASubset: Boolean = True): Integer;
    function FontIndexOf(const AName: string): Integer;
    function FontCount: Integer;
    function AddPage: TPDFWritePage; overload;
    function AddPage(AWidthMM, AHeightMM: Double): TPDFWritePage; overload;
    function AddPage(APaper: TPDFPaperType;
      AOrientation: TPDFPageOrientation = poPortrait): TPDFWritePage; overload;
    { 对象级资源：返回 0 基索引，供页面 DrawForm/PaintShading/SetPatternFill 使用 }
    function AddFormXObject(AWidthMM, AHeightMM: Double;
      const AContent: string): Integer;
    function AddAxialShading(X1, Y1, X2, Y2: Double;
      const AColor1, AColor2: TPDFRGB): Integer;
    function AddRadialShading(CX1, CY1, R1, CX2, CY2, R2: Double;
      const AColor1, AColor2: TPDFRGB): Integer;
    function AddTilingPattern(AWidthMM, AHeightMM, XStepMM, YStepMM: Double;
      const AContent: string): Integer;
    function ExtraObjectCount: Integer;
    procedure SaveToStream(AStream: TStream); virtual;
    procedure SaveToFile(const AFileName: string);
    property Pages: TPDFPages read FPages;
    property Images: TPDFImages read FImages;
    property PageCount: Integer read GetPageCount;
    property Title: string read FTitle write FTitle;
    property Author: string read FAuthor write FAuthor;
    property Subject: string read FSubject write FSubject;
    property Keywords: string read FKeywords write FKeywords;
    property Creator: string read FCreator write FCreator;
  end;

function PDFColor(R, G, B: Byte): TPDFRGB;
function PDFPoint(X, Y: Double): TPDFPoint;
function PDFMerge(ACol1, ARow1, ACol2, ARow2: Integer): TPDFMerge;
function PDFPaperWidthMM(APaper: TPDFPaperType): Double;
function PDFPaperHeightMM(APaper: TPDFPaperType): Double;
function PDFDefaultTableStyle: TPDFTableStyle;
function PDFDefaultChartStyle: TPDFChartStyle;
function PDFDefaultWatermarkStyle: TPDFWatermarkStyle;

implementation

uses
  zlib, fpimage, fpcanvas, fpimgcanv,
  fpreadpng, fpreadjpeg, fpreadbmp, fpwritepng,
  fpqrcodegen, fpimgqrcode, fpimgbarcode;

type
  TIntArray = array of Integer;
  TLongWordArray = array of LongWord;

const
  MM_TO_PT = 72.0 / 25.4;

const
  StdFontNames: array[0..13] of string = (
    'Helvetica', 'Helvetica-Bold', 'Helvetica-Oblique', 'Helvetica-BoldOblique',
    'Courier', 'Courier-Bold', 'Courier-Oblique', 'Courier-BoldOblique',
    'Times-Roman', 'Times-Bold', 'Times-Italic', 'Times-BoldItalic',
    'Symbol', 'ZapfDingbats');

const
  HelveticaWidths: array[32..126] of Integer = (
    278,278,355,556,556,889,667,191,333,333,389,584,278,333,278,278,
    556,556,556,556,556,556,556,556,556,556,278,278,584,584,584,556,
    1015,667,667,722,722,667,611,778,722,278,500,667,556,833,722,778,
    667,778,722,667,611,722,667,944,667,667,611,278,278,278,469,556,
    333,556,556,500,556,556,278,556,556,222,222,500,222,833,556,556,
    556,556,333,500,278,556,500,722,500,500,500,334,260,334,584);
  TimesWidths: array[32..126] of Integer = (
    250,333,408,500,500,833,778,180,333,333,500,564,250,333,250,278,
    500,500,500,500,500,500,500,500,500,500,278,278,564,564,564,444,
    921,722,667,667,722,611,556,722,722,333,389,722,611,889,722,722,
    556,722,667,556,611,722,722,944,722,722,611,333,278,333,469,500,
    333,444,500,444,500,444,333,500,500,278,278,500,278,778,500,500,
    500,500,333,389,278,500,500,722,500,500,444,480,200,480,541);

function StdFontWidths(AIndex: Integer): TIntArray;
var i: Integer;
begin
  SetLength(Result, 95);
  for i := 32 to 126 do
  begin
    if (AIndex >= 4) and (AIndex <= 7) then Result[i-32] := 600
    else if (AIndex >= 8) and (AIndex <= 11) then Result[i-32] := TimesWidths[i]
    else Result[i-32] := HelveticaWidths[i];
  end;
end;

function PDFColor(R, G, B: Byte): TPDFRGB;
begin Result.R:=R; Result.G:=G; Result.B:=B; end;

function PDFPoint(X, Y: Double): TPDFPoint;
begin Result.X:=X; Result.Y:=Y; end;

function PDFMerge(ACol1, ARow1, ACol2, ARow2: Integer): TPDFMerge;
begin
  Result.Col1:=ACol1; Result.Row1:=ARow1;
  Result.Col2:=ACol2; Result.Row2:=ARow2;
end;

function PDFPaperWidthMM(APaper: TPDFPaperType): Double;
begin
  case APaper of
    ptA0: Result:=841; ptA1: Result:=594; ptA2: Result:=420;
    ptA3: Result:=297; ptA4: Result:=210; ptA5: Result:=148; ptA6: Result:=105;
    ptB0: Result:=1000; ptB1: Result:=707; ptB2: Result:=500; ptB3: Result:=353;
    ptB4: Result:=250; ptB5: Result:=176; ptB6: Result:=125;
    ptLetter, ptLegal: Result:=215.9;
  else Result:=PDF_A4_WIDTH;
  end;
end;

function PDFPaperHeightMM(APaper: TPDFPaperType): Double;
begin
  case APaper of
    ptA0: Result:=1189; ptA1: Result:=841; ptA2: Result:=594;
    ptA3: Result:=420; ptA4: Result:=297; ptA5: Result:=210; ptA6: Result:=148;
    ptB0: Result:=1414; ptB1: Result:=1000; ptB2: Result:=707; ptB3: Result:=500;
    ptB4: Result:=353; ptB5: Result:=250; ptB6: Result:=176;
    ptLetter: Result:=279.4; ptLegal: Result:=355.6;
  else Result:=PDF_A4_HEIGHT;
  end;
end;

function PDFDefaultTableStyle: TPDFTableStyle;
begin
  { 默认值与 OFDDefaultTableStyle 对齐；TextColor 为 PDF 扩展字段，
    默认黑表示沿用进入 DrawTable 时的填充色（与 OFD 行为一致） }
  Result.DrawBorder:=True; Result.DrawGrid:=True; Result.LineWidth:=0.25;
  Result.LineColor:=PDFColor(150,150,150); Result.TextColor:=PDFColor(0,0,0);
  Result.HeaderFill:=PDFColor(230,235,245);
  Result.HeaderTitleFill:=Result.HeaderFill;
  Result.FillHeader:=True; Result.HeaderRows:=1; Result.HeaderBold:=True; Result.Padding:=1.5;
  Result.Align:=taLeft; Result.HeaderAlign:=taCenter;
end;

function PDFDefaultChartStyle: TPDFChartStyle;
begin
  Result.ChartTitle:=''; Result.SeriesName:=''; Result.ShowLegend:=True;
  Result.ShowGrid:=True; Result.ShowValueLabels:=False;
  Result.BarColor:=PDFColor(60,120,200); Result.GridColor:=PDFColor(220,220,220);
  Result.AxisColor:=PDFColor(100,100,100); Result.TextColor:=PDFColor(40,40,40);
  Result.LineWidth:=0.3; Result.LabelSize:=0; Result.BarGapRatio:=0.3;
end;

function PDFDefaultWatermarkStyle: TPDFWatermarkStyle;
begin
  Result.FontSize := 20;
  Result.Color := PDFColor(160,160,160);
  Result.Opacity := 0.20;
  Result.Angle := -30;
  Result.Tile := True;
  Result.SpacingX := 0;
  Result.SpacingY := 0;
end;

constructor TPDFExtraObject.Create;
begin
  inherited Create;
  ObjNum := 0;
  Data := '';
  WidthMM := 0; HeightMM := 0;
end;

function NumStr(AValue: Double): string;
begin Result := FormatFloat('0.######', AValue); end;

function PDFEscapeStr(const S: RawByteString): RawByteString;
var i: Integer; c: Byte;
begin
  Result := '';
  for i := 1 to Length(S) do
  begin
    c := Byte(S[i]);
    case c of
      $28,$29,$5C: Result := Result + '\' + AnsiChar(c);
      9: Result := Result + '\t';
      10: Result := Result + '\n';
      13: Result := Result + '\r';
    else
      if c < 32 then Result := Result + '\' + IntToStr(c) + ' '
      else Result := Result + AnsiChar(c);
    end;
  end;
end;

function BytesToHex(const B: RawByteString): RawByteString;
const HexChars: array[0..15] of AnsiChar = '0123456789ABCDEF';
var i: Integer;
begin
  SetLength(Result, Length(B)*2);
  for i := 1 to Length(B) do
  begin
    Result[i*2-1] := HexChars[Byte(B[i]) shr 4];
    Result[i*2] := HexChars[Byte(B[i]) and $0F];
  end;
end;

function UTF8ToCodePoints(const S: RawByteString): TLongWordArray;
var
  i, L: Integer;
  b0,b1,b2,b3: Byte;
  cp: LongWord;
begin
  Result := nil; L := Length(S); i := 1;
  while i <= L do
  begin
    b0 := Byte(S[i]);
    if b0 < $80 then begin cp:=b0; Inc(i); end
    else if (b0 and $E0)=$C0 then
    begin
      if i+1<=L then begin b1:=Byte(S[i+1]); cp:=((b0 and $1F)shl 6)or(b1 and $3F); Inc(i,2); end
      else begin cp:=b0; Inc(i); end;
    end
    else if (b0 and $F0)=$E0 then
    begin
      if i+2<=L then begin
        b1:=Byte(S[i+1]); b2:=Byte(S[i+2]);
        cp:=((b0 and $0F)shl 12)or((b1 and $3F)shl 6)or(b2 and $3F); Inc(i,3);
      end else begin cp:=b0; Inc(i); end;
    end
    else if (b0 and $F8)=$F0 then
    begin
      if i+3<=L then begin
        b1:=Byte(S[i+1]); b2:=Byte(S[i+2]); b3:=Byte(S[i+3]);
        cp:=((b0 and $07)shl 18)or((b1 and $3F)shl 12)or((b2 and $3F)shl 6)or(b3 and $3F); Inc(i,4);
      end else begin cp:=b0; Inc(i); end;
    end
    else begin cp:=b0; Inc(i); end;
    SetLength(Result, Length(Result)+1);
    Result[High(Result)] := cp;
  end;
end;

function UTF16BE(const S: RawByteString): RawByteString;
var cps: array of LongWord; i: Integer; cp: LongWord;
  procedure AddWord(W: Word);
  begin Result := Result + AnsiChar(Byte(W shr 8)) + AnsiChar(Byte(W and $FF)); end;
begin
  Result := '';
  cps := UTF8ToCodePoints(S);
  for i := 0 to High(cps) do
  begin
    cp := cps[i];
    if cp <= $FFFF then AddWord(Word(cp))
    else begin
      cp := cp - $10000;
      AddWord(Word($D800 or (cp shr 10)));
      AddWord(Word($DC00 or (cp and $3FF)));
    end;
  end;
end;

{ 提前定义：供表单/图案/注释等对象级方法调用 }
function Deflate(const Data: RawByteString): RawByteString;
var
  DL: LongWord;
begin
  if Length(Data) = 0 then Exit('');
  DL := compressBound(Length(Data));
  SetLength(Result, DL);
  if compress(pbytef(@Result[1]), @DL, pbytef(@Data[1]), Length(Data)) = 0 then
    SetLength(Result, DL)
  else
    Result := Data;   // 压缩失败：存储为原始流（不设置 Filter）
end;

function PDFDictStr(const S: string): RawByteString;
begin
  Result := '(' + PDFEscapeStr(S) + ')';
end;

constructor TPDFFontItem.Create;
begin
  inherited Create;
  UsedCPs := TStringList.Create;
  UsedCPs.Sorted := True;
  UsedCPs.Duplicates := dupIgnore;
  GIDMap := TStringList.Create;
  ObjNum := 0; DescObjNum := 0; FileObjNum := 0; ToUnicodeObjNum := 0;
  ExtraObjNum := 0;
  IsStandard := False;
end;

destructor TPDFFontItem.Destroy;
begin
  GIDMap.Free;
  UsedCPs.Free;
  inherited Destroy;
end;

procedure TPDFFontItem.MarkUsedText(const AText: string);
var
  cps: array of LongWord;
  i: Integer;
begin
  if IsStandard then
    Exit;
  cps := UTF8ToCodePoints(AText);
  for i := 0 to High(cps) do
    UsedCPs.Add(IntToStr(cps[i]));
end;

procedure TPDFFontItem.MarkUsedCodepoint(ACodePoint: LongWord);
begin
  if not IsStandard then
    UsedCPs.Add(IntToStr(ACodePoint));
end;

{ =====================================================================
  TPDFImages
  ===================================================================== }

constructor TPDFImages.Create(ADocument: TPDFDocument);
begin
  inherited Create;
  FDocument := ADocument;
  FList := TList.Create;
end;

destructor TPDFImages.Destroy;
var
  i: Integer;
begin
  for i := 0 to FList.Count - 1 do
    TObject(FList[i]).Free;
  FList.Free;
  inherited Destroy;
end;

function TPDFImages.GetCount: Integer;
begin
  Result := FList.Count;
end;

function TPDFImages.GetItem(AIndex: Integer): TPDFImageItem;
begin
  Result := TPDFImageItem(FList[AIndex]);
end;

{ 从 fcl-image 位图提取 RGB 像素并生成 FlateDecode 流 }
function MakeRGBStream(Img: TFPCustomImage; out W, H: Integer): RawByteString;
var
  x, y: Integer;
  c: TFPColor;
begin
  W := Img.Width; H := Img.Height;
  SetLength(Result, W * H * 3);
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
    begin
      c := Img.Colors[x, y];
      Result[(y * W + x) * 3 + 1] := AnsiChar(Byte(c.Red shr 8));
      Result[(y * W + x) * 3 + 2] := AnsiChar(Byte(c.Green shr 8));
      Result[(y * W + x) * 3 + 3] := AnsiChar(Byte(c.Blue shr 8));
    end;
end;

function TPDFImages.AddFromFile(const AFileName: string): Integer;
var
  Item: TPDFImageItem;
  Ext: string;
  FS: TFileStream;
  Img: TFPMemoryImage;
  Reader: TFPCustomImageReader;
  Raw: RawByteString;
  W, H: Integer;
begin
  if not FileExists(AFileName) then
    raise EPDFWriterError.CreateFmt('图片文件不存在: %s', [AFileName]);
  Ext := LowerCase(ExtractFileExt(AFileName));
  Item := TPDFImageItem.Create;
  Item.SourceFile := AFileName;
  Item.Ext := Ext;
  Item.ObjNum := 0; Item.SMaskObjNum := 0;
  try
    Img := TFPMemoryImage.Create(1, 1);
    try
      if Ext = '.jpg' then Reader := TFPReaderJPEG.Create
      else if Ext = '.bmp' then Reader := TFPReaderBMP.Create
      else Reader := TFPReaderPNG.Create;
      try
        Img.LoadFromFile(AFileName, Reader);
        Raw := MakeRGBStream(Img, W, H);
        Item.Data := Raw;
        Item.WidthPx := W; Item.HeightPx := H;
      finally
        Reader.Free;
      end;
    finally
      Img.Free;
    end;
    { PNG/JPEG/BMP 统一解码为 RGB 像素，用 FlateDecode 嵌入 PDF }
    Item.ColorSpace := 'DeviceRGB';
    Item.Bits := 8;
    Item.Filter := 'FlateDecode';
    Result := FList.Add(Item);
  except
    Item.Free;
    raise;
  end;
end;

function TPDFImages.AddFromPngBytes(const AData: RawByteString): Integer;
var
  Item: TPDFImageItem;
  MS: TMemoryStream;
  Img: TFPMemoryImage;
  Reader: TFPReaderPNG;
  Raw: RawByteString;
  W, H: Integer;
begin
  Item := TPDFImageItem.Create;
  Item.Ext := '.png';
  Item.ObjNum := 0; Item.SMaskObjNum := 0;
  MS := TMemoryStream.Create;
  try
    if Length(AData) > 0 then
      MS.WriteBuffer(AData[1], Length(AData));
    MS.Position := 0;
    Img := TFPMemoryImage.Create(1, 1);
    try
      Reader := TFPReaderPNG.Create;
      try
        Img.LoadFromStream(MS, Reader);
        Raw := MakeRGBStream(Img, W, H);
        Item.Data := Raw;
        Item.WidthPx := W; Item.HeightPx := H;
      finally
        Reader.Free;
      end;
    finally
      Img.Free;
    end;
  finally
    MS.Free;
  end;
  Item.ColorSpace := 'DeviceRGB';
  Item.Bits := 8;
  Item.Filter := 'FlateDecode';
  Result := FList.Add(Item);
end;
{ =====================================================================
  TPDFPages
  ===================================================================== }

{ =====================================================================
  TPDFWritePage —— 绘图
  ===================================================================== }

constructor TPDFWritePage.Create(ADocument: TPDFDocument; AWidthMM, AHeightMM: Double);
begin
  inherited Create;
  FDocument := ADocument; FWidth := AWidthMM; FHeight := AHeightMM;
  FContent := TStringList.Create;
  FTopContent := TStringList.Create;
  FStrokeColor := PDFColor(0,0,0); FFillColor := PDFColor(0,0,0);
  FLineWidth := 0.2; FFontIndex := 0; FFontSize := 3.5;
  FFontBold := False; FFontItalic := False;
  FContentObjNum := 0; FPageObjNum := 0;
  FAnnotObjNums := TStringList.Create;
  FWaterStates := TStringList.Create;
  ResetPath;
end;

destructor TPDFWritePage.Destroy;
begin
  FWaterStates.Free;
  FAnnotObjNums.Free;
  FTopContent.Free;
  FContent.Free;
  inherited Destroy;
end;

procedure TPDFWritePage.Emit(const S: string);
begin FContent.Add(S); end;

procedure TPDFWritePage.EmitTop(const S: string);
begin FTopContent.Add(S); end;

function TPDFWritePage.CurFontName: string;
begin
  if (FFontIndex>=0) and (FFontIndex<FDocument.FontCount) then
    Result := TPDFFontItem(FDocument.FFonts[FFontIndex]).Name
  else Result := 'Helvetica';
end;

procedure TPDFWritePage.SetFont(AFontIndex: Integer; ASize: Double; ABold, AItalic: Boolean);
begin
  if (AFontIndex<0) or (AFontIndex>=FDocument.FontCount) then
    raise EPDFWriterError.CreateFmt('字体索引越界: %d',[AFontIndex]);
  FFontIndex := AFontIndex; FFontSize := ASize;
  FFontBold := ABold; FFontItalic := AItalic;
end;

procedure TPDFWritePage.SetFont(const AFamilyName: string; ASize: Double; ABold, AItalic: Boolean);
var idx: Integer;
begin
  idx := FDocument.FindFontIndexByName(AFamilyName);
  if idx < 0 then
  begin
    if FileExists(AFamilyName) then idx := FDocument.AddFont('', AFamilyName, True)
    else idx := FDocument.AddFont(AFamilyName);
  end;
  SetFont(idx, ASize, ABold, AItalic);
end;

procedure TPDFWritePage.SetStrokeColor(R,G,B: Byte);
begin FStrokeColor := PDFColor(R,G,B); end;
procedure TPDFWritePage.SetStrokeColor(const AColor: TPDFRGB);
begin FStrokeColor := AColor; end;
procedure TPDFWritePage.SetFillColor(R,G,B: Byte);
begin FFillColor := PDFColor(R,G,B); end;
procedure TPDFWritePage.SetFillColor(const AColor: TPDFRGB);
begin FFillColor := AColor; end;
procedure TPDFWritePage.SetLineWidth(AWidthMM: Double);
begin if AWidthMM<0 then AWidthMM:=0; FLineWidth:=AWidthMM; end;

procedure TPDFWritePage.WriteText(X, Y: Double; const AText: string);
var
  Item: TPDFFontItem;
  fs: Double;
  hex, s: RawByteString;
  cps: array of LongWord;
  i: Integer;
begin
  if AText = '' then Exit;
  Item := TPDFFontItem(FDocument.FFonts[FFontIndex]);
  Item.MarkUsedText(AText);
  fs := FFontSize;
  Emit('BT');
  Emit('/F' + IntToStr(FFontIndex) + ' ' + NumStr(fs) + ' Tf');
  Emit(NumStr(FFillColor.R/255)+' '+NumStr(FFillColor.G/255)+' '+NumStr(FFillColor.B/255)+' rg');
  { 页内容流开头统一用 cm 做了 Y 翻转(d=-MM_TO_PT)以适配左上原点坐标。
    TrueType/PDF 字形轮廓 Y 轴向上，若 Tm 的 d 仍为 +1，文字会随全局
    变换被二次翻转，表现为上下镜像。这里令 d=-1 抵消，使文字正向。 }
  Emit('1 0 0 -1 '+NumStr(X)+' '+NumStr(Y)+' Tm');
  if Item.IsStandard then
  begin
    cps := UTF8ToCodePoints(AText);
    s := '';
    for i := 0 to High(cps) do
    begin
      if cps[i] < 256 then s := s + AnsiChar(Byte(cps[i]))
      else s := s + '?';
    end;
    Emit('(' + PDFEscapeStr(s) + ') Tj');
  end
  else
  begin
    hex := UTF16BE(AText);
    Emit('<' + BytesToHex(hex) + '> Tj');
  end;
  Emit('ET');
end;

function TPDFWritePage.TextWidth(const AText: string): Double;
var
  Item: TPDFFontItem;
  cps: array of LongWord;
  i, idx, total: Integer;
  widths: TIntArray;
begin
  Result := 0;
  if AText='' then Exit;
  Item := TPDFFontItem(FDocument.FFonts[FFontIndex]);
  if Item.IsStandard then
  begin
    idx := 0;
    for idx := 0 to 13 do if StdFontNames[idx]=Item.FamilyName then Break;
    widths := StdFontWidths(idx);
    cps := UTF8ToCodePoints(AText); total := 0;
    for i := 0 to High(cps) do
      if (cps[i]>=32) and (cps[i]<=126) then Inc(total, widths[cps[i]-32]);
    Result := total/1000*FFontSize;
  end
  else
  begin
    cps := UTF8ToCodePoints(AText);
    Result := Length(cps)*FFontSize;
  end;
end;

procedure TPDFWritePage.DrawLine(X1,Y1,X2,Y2: Double);
begin
  Emit(NumStr(FStrokeColor.R/255)+' '+NumStr(FStrokeColor.G/255)+' '+NumStr(FStrokeColor.B/255)+' RG');
  Emit(NumStr(FLineWidth)+' w');
  Emit(NumStr(X1)+' '+NumStr(Y1)+' m '+NumStr(X2)+' '+NumStr(Y2)+' l S');
end;

procedure TPDFWritePage.DrawRect(X,Y,W,H: Double; AFill, AStroke: Boolean);
var op: string;
begin
  if AFill and AStroke then op:='B' else if AFill then op:='f' else op:='S';
  Emit(NumStr(FStrokeColor.R/255)+' '+NumStr(FStrokeColor.G/255)+' '+NumStr(FStrokeColor.B/255)+' RG');
  Emit(NumStr(FFillColor.R/255)+' '+NumStr(FFillColor.G/255)+' '+NumStr(FFillColor.B/255)+' rg');
  Emit(NumStr(FLineWidth)+' w');
  Emit(NumStr(X)+' '+NumStr(Y)+' '+NumStr(W)+' '+NumStr(H)+' re '+op);
end;

procedure TPDFWritePage.DrawRoundedRect(X,Y,W,H,ARadius: Double; AFill, AStroke: Boolean);
const K = 0.5522847498;
var r: string; op: string;
begin
  if AFill and AStroke then op:='B' else if AFill then op:='f' else op:='S';
  r := NumStr(X+ARadius)+' '+NumStr(Y)+' m ';
  r := r+NumStr(X+W-ARadius)+' '+NumStr(Y)+' l ';
  r := r+NumStr(X+W-ARadius+K*ARadius)+' '+NumStr(Y)+' '+NumStr(X+W)+' '+NumStr(Y+ARadius-K*ARadius)+' '+NumStr(X+W)+' '+NumStr(Y+ARadius)+' c ';
  r := r+NumStr(X+W)+' '+NumStr(Y+H-ARadius)+' l ';
  r := r+NumStr(X+W)+' '+NumStr(Y+H-ARadius+K*ARadius)+' '+NumStr(X+W-ARadius+K*ARadius)+' '+NumStr(Y+H)+' '+NumStr(X+W-ARadius)+' '+NumStr(Y+H)+' c ';
  r := r+NumStr(X+ARadius)+' '+NumStr(Y+H)+' l ';
  r := r+NumStr(X+ARadius-K*ARadius)+' '+NumStr(Y+H)+' '+NumStr(X)+' '+NumStr(Y+H-ARadius+K*ARadius)+' '+NumStr(X)+' '+NumStr(Y+H-ARadius)+' c ';
  r := r+NumStr(X)+' '+NumStr(Y+ARadius)+' l ';
  r := r+NumStr(X)+' '+NumStr(Y+ARadius-K*ARadius)+' '+NumStr(X+ARadius-K*ARadius)+' '+NumStr(Y)+' '+NumStr(X+ARadius)+' '+NumStr(Y)+' c h '+op;
  Emit(NumStr(FStrokeColor.R/255)+' '+NumStr(FStrokeColor.G/255)+' '+NumStr(FStrokeColor.B/255)+' RG');
  Emit(NumStr(FFillColor.R/255)+' '+NumStr(FFillColor.G/255)+' '+NumStr(FFillColor.B/255)+' rg');
  Emit(NumStr(FLineWidth)+' w');
  Emit(r);
end;

procedure TPDFWritePage.DrawEllipse(X,Y,W,H: Double; AFill, AStroke: Boolean);
const K = 0.5522847498;
var cx,cy,rx,ry: Double; op,r: string;
begin
  rx:=W/2; ry:=H/2; cx:=X+rx; cy:=Y+ry;
  if AFill and AStroke then op:='B' else if AFill then op:='f' else op:='S';
  r := NumStr(cx+rx)+' '+NumStr(cy)+' m ';
  r := r+NumStr(cx+rx)+' '+NumStr(cy+K*ry)+' '+NumStr(cx+K*rx)+' '+NumStr(cy+ry)+' '+NumStr(cx)+' '+NumStr(cy+ry)+' c ';
  r := r+NumStr(cx-K*rx)+' '+NumStr(cy+ry)+' '+NumStr(cx-rx)+' '+NumStr(cy+K*ry)+' '+NumStr(cx-rx)+' '+NumStr(cy)+' c ';
  r := r+NumStr(cx-rx)+' '+NumStr(cy-K*ry)+' '+NumStr(cx-K*rx)+' '+NumStr(cy-ry)+' '+NumStr(cx)+' '+NumStr(cy-ry)+' c ';
  r := r+NumStr(cx+K*rx)+' '+NumStr(cy-ry)+' '+NumStr(cx+rx)+' '+NumStr(cy-K*ry)+' '+NumStr(cx+rx)+' '+NumStr(cy)+' c h '+op;
  Emit(NumStr(FStrokeColor.R/255)+' '+NumStr(FStrokeColor.G/255)+' '+NumStr(FStrokeColor.B/255)+' RG');
  Emit(NumStr(FFillColor.R/255)+' '+NumStr(FFillColor.G/255)+' '+NumStr(FFillColor.B/255)+' rg');
  Emit(r);
end;

procedure TPDFWritePage.DrawCircle(CX,CY,R: Double; AFill, AStroke: Boolean);
begin DrawEllipse(CX-R,CY-R,R*2,R*2,AFill,AStroke); end;

procedure TPDFWritePage.DrawPolyline(const APoints: array of TPDFPoint);
var i: Integer;
begin
  if Length(APoints)<2 then Exit;
  Emit(NumStr(FStrokeColor.R/255)+' '+NumStr(FStrokeColor.G/255)+' '+NumStr(FStrokeColor.B/255)+' RG');
  Emit(NumStr(FLineWidth)+' w');
  Emit(NumStr(APoints[0].X)+' '+NumStr(APoints[0].Y)+' m');
  for i:=1 to High(APoints) do Emit(NumStr(APoints[i].X)+' '+NumStr(APoints[i].Y)+' l');
  Emit('S');
end;

procedure TPDFWritePage.DrawPolygon(const APoints: array of TPDFPoint;
  AFill, AStroke: Boolean);
var i: Integer; op: string;
begin
  if Length(APoints)<3 then Exit;
  if AFill and AStroke then op := 'B'
  else if AFill then op := 'f'
  else op := 'S';
  Emit(NumStr(FStrokeColor.R/255)+' '+NumStr(FStrokeColor.G/255)+' '+NumStr(FStrokeColor.B/255)+' RG');
  Emit(NumStr(FFillColor.R/255)+' '+NumStr(FFillColor.G/255)+' '+NumStr(FFillColor.B/255)+' rg');
  Emit(NumStr(FLineWidth)+' w');
  Emit(NumStr(APoints[0].X)+' '+NumStr(APoints[0].Y)+' m');
  for i:=1 to High(APoints) do Emit(NumStr(APoints[i].X)+' '+NumStr(APoints[i].Y)+' l');
  Emit('h '+op);
end;
procedure TPDFWritePage.DrawPath(const APathData: string; AFill, AStroke: Boolean);
var
  Tokens: TStringList;
  i: Integer;
  tok, outstr, op: string;
  nums: array of Double; nn: Integer;
begin
  Tokens := TStringList.Create;
  try
    i := 1;
    while i <= Length(APathData) do
    begin
      if APathData[i] in ['0'..'9','.','-','+'] then
      begin
        tok := '';
        while (i<=Length(APathData)) and (APathData[i] in ['0'..'9','.','-','+','e','E']) do
        begin tok:=tok+APathData[i]; Inc(i); end;
        Tokens.Add(tok);
      end
      else if APathData[i] in ['A'..'Z','a'..'z'] then
      begin Tokens.Add(APathData[i]); Inc(i); end
      else Inc(i);
    end;
    nn := 0; outstr := '';
    for i := 0 to Tokens.Count-1 do
    begin
      tok := Tokens[i];
      if Length(tok)=1 then
      begin
        outstr := outstr + tok + ' ';
      end
      else
      begin
        SetLength(nums, nn+1);
        nums[nn] := StrToFloatDef(tok, 0); Inc(nn);
      end;
    end;
    if AFill and AStroke then op:='B' else if AFill then op:='f' else op:='S';
    Emit(NumStr(FStrokeColor.R/255)+' '+NumStr(FStrokeColor.G/255)+' '+NumStr(FStrokeColor.B/255)+' RG');
    Emit(NumStr(FFillColor.R/255)+' '+NumStr(FFillColor.G/255)+' '+NumStr(FFillColor.B/255)+' rg');
    Emit(outstr + op);
  finally Tokens.Free; end;
end;

{ ---------- 状态式路径 ---------- }

procedure TPDFWritePage.ResetPath;
begin SetLength(FPathOps,0); FPathHasCur:=False; end;

procedure TPDFWritePage.MoveTo(X,Y: Double);
begin MoveTo(PDFPoint(X,Y)); end;

procedure TPDFWritePage.MoveTo(const APos: TPDFPoint);
begin
  SetLength(FPathOps,Length(FPathOps)+1);
  FPathOps[High(FPathOps)].Kind:=poMove;
  FPathOps[High(FPathOps)].P1:=APos;
  FPathCur:=APos; FPathStart:=APos; FPathHasCur:=True;
end;

procedure TPDFWritePage.LineTo(X,Y: Double);
begin LineTo(PDFPoint(X,Y)); end;

procedure TPDFWritePage.LineTo(const APos: TPDFPoint);
begin
  if not FPathHasCur then MoveTo(APos);
  SetLength(FPathOps,Length(FPathOps)+1);
  FPathOps[High(FPathOps)].Kind:=poLine;
  FPathOps[High(FPathOps)].P1:=APos;
  FPathCur:=APos;
end;

procedure TPDFWritePage.CubicCurveTo(X1,Y1,X2,Y2,XTo,YTo: Double);
begin CubicCurveTo(PDFPoint(X1,Y1),PDFPoint(X2,Y2),PDFPoint(XTo,YTo)); end;

procedure TPDFWritePage.CubicCurveTo(const ACtrl1,ACtrl2,ATo: TPDFPoint);
begin
  if not FPathHasCur then MoveTo(ACtrl1);
  SetLength(FPathOps,Length(FPathOps)+1);
  FPathOps[High(FPathOps)].Kind:=poCubic;
  FPathOps[High(FPathOps)].P1:=ACtrl1;
  FPathOps[High(FPathOps)].P2:=ACtrl2;
  FPathOps[High(FPathOps)].P3:=ATo;
  FPathCur:=ATo;
end;

procedure TPDFWritePage.CubicCurveToV(X2,Y2,XTo,YTo: Double);
begin CubicCurveTo(FPathCur,PDFPoint(X2,Y2),PDFPoint(XTo,YTo)); end;
procedure TPDFWritePage.CubicCurveToV(const ACtrl2,ATo: TPDFPoint);
begin CubicCurveTo(FPathCur,ACtrl2,ATo); end;
procedure TPDFWritePage.CubicCurveToY(X1,Y1,XTo,YTo: Double);
begin CubicCurveTo(PDFPoint(X1,Y1),PDFPoint(XTo,YTo),PDFPoint(XTo,YTo)); end;
procedure TPDFWritePage.CubicCurveToY(const ACtrl1,ATo: TPDFPoint);
begin CubicCurveTo(ACtrl1,ATo,ATo); end;

procedure TPDFWritePage.ClosePath;
begin
  SetLength(FPathOps,Length(FPathOps)+1);
  FPathOps[High(FPathOps)].Kind:=poClose;
  FPathCur:=FPathStart;
end;

procedure TPDFWritePage.EmitPendingPath(AFill, AStroke, AEvenOdd: Boolean);
var i: Integer; s, op: string;
begin
  if Length(FPathOps)=0 then Exit;
  s := '';
  for i:=0 to High(FPathOps) do
    with FPathOps[i] do
      case Kind of
        poMove: s:=s+NumStr(P1.X)+' '+NumStr(P1.Y)+' m ';
        poLine: s:=s+NumStr(P1.X)+' '+NumStr(P1.Y)+' l ';
        poCubic: s:=s+NumStr(P1.X)+' '+NumStr(P1.Y)+' '+NumStr(P2.X)+' '+NumStr(P2.Y)+' '+NumStr(P3.X)+' '+NumStr(P3.Y)+' c ';
        poClose: s:=s+'h ';
      end;
  if AFill and AStroke then begin if AEvenOdd then op:='B*' else op:='B'; end
  else if AFill then begin if AEvenOdd then op:='f*' else op:='f'; end
  else if AStroke then op:='S' else op:='n';
  Emit(NumStr(FStrokeColor.R/255)+' '+NumStr(FStrokeColor.G/255)+' '+NumStr(FStrokeColor.B/255)+' RG');
  Emit(NumStr(FFillColor.R/255)+' '+NumStr(FFillColor.G/255)+' '+NumStr(FFillColor.B/255)+' rg');
  Emit(NumStr(FLineWidth)+' w');
  Emit(s+op);
  ResetPath;
end;

procedure TPDFWritePage.ClosePathStroke;
begin ClosePath; EmitPendingPath(False,True,False); end;
procedure TPDFWritePage.StrokePath;
begin EmitPendingPath(False,True,False); end;
procedure TPDFWritePage.FillPath;
begin EmitPendingPath(True,False,False); end;
procedure TPDFWritePage.FillEvenOddPath;
begin EmitPendingPath(True,False,True); end;
procedure TPDFWritePage.FillStrokePath;
begin EmitPendingPath(True,True,False); end;
procedure TPDFWritePage.FillEvenOddStrokePath;
begin EmitPendingPath(True,True,True); end;

{ ---------- 图片 ---------- }

procedure TPDFWritePage.DrawImage(X,Y,W,H: Double; AImageIndex: Integer);
var Item: TPDFImageItem;
begin
  if (AImageIndex<0) or (AImageIndex>=FDocument.Images.Count) then
    raise EPDFWriterError.CreateFmt('图片索引越界: %d',[AImageIndex]);
  Item := FDocument.Images[AImageIndex];
  if Item.ObjNum=0 then Item.ObjNum := FDocument.AllocObjNum;
  Emit('q');
  Emit(NumStr(W)+' 0 0 '+NumStr(H)+' '+NumStr(X)+' '+NumStr(Y)+' cm');
  Emit('/Im'+IntToStr(AImageIndex)+' Do');
  Emit('Q');
end;

procedure TPDFWritePage.DrawImage(X,Y,W,H: Double; const AFileName: string);
var idx: Integer;
begin
  idx := FDocument.Images.AddFromFile(AFileName);
  DrawImage(X,Y,W,H,idx);
end;

{ ---------- QR / 条码 ---------- }

procedure TPDFWritePage.DrawQRCode(X,Y,Size: Double; const AText: string);
var Gen: TImageQRCodeGenerator; Writer: TFPWriterPNG;
    MS: TMemoryStream; Data: RawByteString; Idx: Integer;
begin
  if Size<=0 then raise EPDFWriterError.Create('二维码边长必须大于 0');
  if AText='' then raise EPDFWriterError.Create('二维码内容不能为空');
  Gen := TImageQRCodeGenerator.Create;
  Writer := TFPWriterPNG.Create;
  MS := TMemoryStream.Create;
  try
    Gen.ErrorCorrectionLevel := EccMEDIUM;
    Gen.Mask := mpAuto;
    Gen.PixelSize := 8;
    Gen.Border := 4;
    Gen.Generate(AText);
    if Gen.Size<=0 then raise EPDFWriterError.Create('二维码内容过长或无法编码');
    if not Gen.SaveToStream(MS,Writer) then raise EPDFWriterError.Create('二维码 PNG 生成失败');
    SetLength(Data,MS.Size);
    if MS.Size>0 then Move(MS.Memory^,Data[1],MS.Size);
    Idx := FDocument.Images.AddFromPngBytes(Data);
  finally MS.Free; Writer.Free; Gen.Free; end;
  DrawImage(X,Y,Size,Size,Idx);
end;

procedure TPDFWritePage.DrawQRCode(X,Y,Size: Double; ANumber: Int64);
begin DrawQRCode(X,Y,Size,IntToStr(ANumber)); end;

function TPDFWritePage.DrawBarcode(X,Y,W,H: Double; const AText: string;
  AEncoding: TBarcodeEncoding; AShowText: Boolean): Double;
const MODULE_PX=3; QUIET_MODULES=10; IMG_H=120;
var BarImg,Im: TFPCustomImage; Writer: TFPWriterPNG; MS: TMemoryStream;
    Data: RawByteString; BarW,Quiet,ImgW,ix,iy: Integer; Idx: Integer; TextH: Double;
begin
  if (W<=0) or (H<=0) then raise EPDFWriterError.Create('条码宽高必须大于 0');
  if AText='' then raise EPDFWriterError.Create('条码内容不能为空');
  BarW := CalcStringWidthInBarCodeEncoding(AText,AEncoding,MODULE_PX,2.0);
  if BarW<=0 then raise EPDFWriterError.CreateFmt('条码内容无法用该码制编码: %s',[AText]);
  Quiet := MODULE_PX*QUIET_MODULES; ImgW := BarW+2*Quiet;
  BarImg := TFPCompactImgGray8Bit.Create(BarW,IMG_H);
  Im := TFPCompactImgGray8Bit.Create(ImgW,IMG_H);
  Writer := TFPWriterPNG.Create; MS := TMemoryStream.Create;
  try
    for iy:=0 to IMG_H-1 do for ix:=0 to BarW-1 do BarImg[ix,iy]:=colWhite;
    for iy:=0 to IMG_H-1 do for ix:=0 to ImgW-1 do Im[ix,iy]:=colWhite;
    fpimgbarcode.DrawBarCode(BarImg,AText,AEncoding,MODULE_PX,2.0);
    for iy:=0 to IMG_H-1 do for ix:=0 to BarW-1 do Im[ix+Quiet,iy]:=BarImg[ix,iy];
    Im.SaveToStream(MS,Writer);
    if MS.Size<=0 then raise EPDFWriterError.Create('条码 PNG 生成失败');
    SetLength(Data,MS.Size); Move(MS.Memory^,Data[1],MS.Size);
    Idx := FDocument.Images.AddFromPngBytes(Data);
  finally MS.Free; Writer.Free; Im.Free; BarImg.Free; end;
  DrawImage(X,Y,W,H,Idx);
  Result := H;
  if AShowText then
  begin
    TextH := FFontSize+1;
    WriteText(X+W/2-TextWidth(AText)/2,Y+H+TextH,AText);
    Result := H+TextH;
  end;
end;

function TPDFWritePage.DrawBarcode(X,Y,W,H: Double; ANumber: Int64;
  AEncoding: TBarcodeEncoding; AShowText: Boolean): Double;
begin Result := DrawBarcode(X,Y,W,H,IntToStr(ANumber),AEncoding,AShowText); end;
{ ---------- 表格 ---------- }

function WrapCells(const AText: string): TPDFStringArray;
var i, n, start: Integer; s: string;
begin
  Result := nil; n := Length(AText); i := 1; start := 1;
  while i <= n do
  begin
    if (AText[i]=#10) or (AText[i]=#13) then
    begin
      SetLength(Result,Length(Result)+1);
      Result[High(Result)] := Copy(AText,start,i-start);
      if (AText[i]=#13) and (i<n) and (AText[i+1]=#10) then Inc(i);
      start := i+1;
    end;
    Inc(i);
  end;
  if start <= n then
  begin
    SetLength(Result,Length(Result)+1);
    Result[High(Result)] := Copy(AText,start,n-start+1);
  end;
  if Length(Result)=0 then begin SetLength(Result,1); Result[0]:=''; end;
end;

{ 在 WrapCells 基础上按可用宽度折行：先处理显式换行，再按 UTF-8 字符边界切分，
  避免截断多字节字符导致乱码 }
function TPDFWritePage.WrapToWidth(const AText: string; AMaxW: Double): TPDFStringArray;
var
  base: TPDFStringArray;
  i, j, k, n, start, len, b: Integer;
  bounds: array of Integer;   // bounds[t]：第 t 个字符的起始字节（1 基）；bounds[n] 为结尾
  piece: string;
begin
  Result := nil;
  base := WrapCells(AText);
  for i := 0 to High(base) do
  begin
    if TextWidth(base[i]) <= AMaxW then
    begin
      SetLength(Result, Length(Result)+1);
      Result[High(Result)] := base[i];
      Continue;
    end;
    len := Length(base[i]);
    SetLength(bounds, len + 1);
    n := 0;
    bounds[0] := 1;
    j := 1;
    while j <= len do
    begin
      b := Ord(base[i][j]);
      if b < $80 then k := j + 1
      else if (b and $E0) = $C0 then k := j + 2
      else if (b and $F0) = $E0 then k := j + 3
      else if (b and $F8) = $F0 then k := j + 4
      else k := j + 1;   // 孤立续字节：按单字节推进
      if k > len + 1 then k := len + 1;
      j := k;
      Inc(n);
      bounds[n] := j;
    end;
    start := 0;
    for k := 1 to n do
    begin
      piece := Copy(base[i], bounds[start], bounds[k] - bounds[start]);
      if TextWidth(piece) > AMaxW then
      begin
        if k - 1 > start then
        begin
          SetLength(Result, Length(Result)+1);
          Result[High(Result)] := Copy(base[i], bounds[start], bounds[k-1] - bounds[start]);
          start := k - 1;
        end
        else
        begin
          { 单个字符超宽：仍独占一行，避免死循环 }
          SetLength(Result, Length(Result)+1);
          Result[High(Result)] := Copy(base[i], bounds[start], bounds[k] - bounds[start]);
          start := k;
        end;
      end;
    end;
    if start < n then
    begin
      SetLength(Result, Length(Result)+1);
      Result[High(Result)] := Copy(base[i], bounds[start], bounds[n] - bounds[start]);
    end;
  end;
  if Length(Result)=0 then begin SetLength(Result,1); Result[0]:=''; end;
end;

function TPDFWritePage.DrawTable(X,Y: Double; AColCount: Integer;
  const AColWidths, ARowHeights: array of Double;
  const ACells: array of string; const AStyle: TPDFTableStyle): Double;
begin
  Result := DrawTable(X,Y,AColCount,AColWidths,ARowHeights,ACells,AStyle,[]);
end;

function TPDFWritePage.DrawTable(X,Y: Double; AColCount: Integer;
  const AColWidths, ARowHeights: array of Double;
  const ACells: array of string; const AStyle: TPDFTableStyle;
  const AMerges: array of TPDFMerge): Double;
var
  rowCount, r, c, j, m, cellIdx, segStart, headerRows: Integer;
  colX, rowY, rowH, mergeNeedH: array of Double;
  wrapped: array of TPDFStringArray;
  cellMerge: array of Integer;
  totalW, availW, lineH, vPad, needH, maxNeedH, deficit: Double;
  colW, rowTop, blockH, tx, by, w, mergeW, mergeH: Double;
  hidden: Boolean;
  textColor, saveStroke, saveFill: TPDFRGB;
  saveFontIndex: Integer;
  saveFontSize, saveLineWidth: Double;
  saveBold, saveItalic: Boolean;
  align: TPDFTableAlign;
  s: string;
begin
  { 参数校验：与 OFD DrawTable 保持一致 }
  if FFontIndex < 0 then
    raise EPDFWriterError.Create('尚未设置字体，请先调用 SetFont');
  if AColCount <= 0 then
    raise EPDFWriterError.Create('表格列数必须大于 0');
  if Length(AColWidths) <> AColCount then
    raise EPDFWriterError.CreateFmt('列宽数组长度(%d)与列数(%d)不一致',
      [Length(AColWidths), AColCount]);
  rowCount := Length(ARowHeights);
  if rowCount <= 0 then
    raise EPDFWriterError.Create('表格至少需一行');
  if Length(ACells) <> AColCount * rowCount then
    raise EPDFWriterError.CreateFmt('单元格数量(%d)与 %d 列 %d 行不匹配',
      [Length(ACells), AColCount, rowCount]);
  if AStyle.LineWidth <= 0 then
    raise EPDFWriterError.Create('表格线宽必须大于 0');
  if AStyle.HeaderRows < 0 then
    raise EPDFWriterError.Create('表头行数不能小于 0');
  headerRows := AStyle.HeaderRows;
  if headerRows > rowCount then headerRows := rowCount;

  saveFontIndex := FFontIndex; saveFontSize := FFontSize;
  saveBold := FFontBold; saveItalic := FFontItalic;
  saveStroke := FStrokeColor; saveFill := FFillColor;
  saveLineWidth := FLineWidth;
  FFontSize := saveFontSize;

  { 列边界 }
  SetLength(colX, AColCount + 1);
  colX[0] := 0;
  for c := 0 to AColCount - 1 do
  begin
    if AColWidths[c] <= 0 then
      raise EPDFWriterError.CreateFmt('第 %d 列宽必须大于 0', [c + 1]);
    colX[c + 1] := colX[c] + AColWidths[c];
  end;
  totalW := colX[AColCount];

  { 合并区归属表：校验越界与重叠 }
  SetLength(cellMerge, AColCount * rowCount);
  for cellIdx := 0 to High(cellMerge) do cellMerge[cellIdx] := -1;
  SetLength(mergeNeedH, Length(AMerges));
  for m := 0 to High(AMerges) do
    with AMerges[m] do
    begin
      if (Col1 < 0) or (Col2 >= AColCount) or (Col1 > Col2) or
         (Row1 < 0) or (Row2 >= rowCount) or (Row1 > Row2) then
        raise EPDFWriterError.CreateFmt('合并区 %d 越界或行列顺序错误', [m + 1]);
      for r := Row1 to Row2 do
        for c := Col1 to Col2 do
        begin
          cellIdx := r * AColCount + c;
          if cellMerge[cellIdx] >= 0 then
            raise EPDFWriterError.CreateFmt('合并区 %d 与其他区域重叠', [m + 1]);
          cellMerge[cellIdx] := m;
        end;
    end;

  { 折行：主格按合并后总列宽，被覆盖格不参与 }
  lineH := FFontSize * 1.35;
  vPad := AStyle.Padding * 0.6;
  SetLength(wrapped, AColCount * rowCount);
  SetLength(rowH, rowCount);
  for r := 0 to rowCount - 1 do
  begin
    if ARowHeights[r] <= 0 then
      raise EPDFWriterError.CreateFmt('第 %d 行高必须大于 0', [r + 1]);
    rowH[r] := ARowHeights[r];
  end;
  for r := 0 to rowCount - 1 do
  begin
    maxNeedH := 0;
    for c := 0 to AColCount - 1 do
    begin
      cellIdx := r * AColCount + c;
      m := cellMerge[cellIdx];
      if (m >= 0) and ((r <> AMerges[m].Row1) or (c <> AMerges[m].Col1)) then Continue;
      if m >= 0 then
        availW := colX[AMerges[m].Col2 + 1] - colX[AMerges[m].Col1] - 2 * AStyle.Padding
      else
        availW := AColWidths[c] - 2 * AStyle.Padding;
      if availW <= 0 then availW := 1;
      wrapped[cellIdx] := WrapToWidth(ACells[cellIdx], availW);
      needH := Length(wrapped[cellIdx]) * lineH + 2 * vPad;
      if m >= 0 then
        mergeNeedH[m] := mergeNeedH[m] + needH
      else if needH > maxNeedH then
        maxNeedH := needH;
    end;
    if maxNeedH > rowH[r] then rowH[r] := maxNeedH;
  end;

  { 跨行合并所需高度分摊到覆盖行 }
  for m := 0 to High(AMerges) do
  begin
    deficit := 0;
    for r := AMerges[m].Row1 to AMerges[m].Row2 do
      deficit := deficit + rowH[r];
    deficit := mergeNeedH[m] - deficit;
    if deficit > 0 then
    begin
      deficit := deficit / (AMerges[m].Row2 - AMerges[m].Row1 + 1);
      for r := AMerges[m].Row1 to AMerges[m].Row2 do
        rowH[r] := rowH[r] + deficit;
    end;
  end;

  SetLength(rowY, rowCount + 1);
  rowY[0] := Y;
  for r := 0 to rowCount - 1 do rowY[r + 1] := rowY[r] + rowH[r];

  { 文字颜色：默认沿用进入时填充色（与 OFD 一致）；TextColor 非黑时覆盖 }
  textColor := saveFill;
  if (AStyle.TextColor.R <> 0) or (AStyle.TextColor.G <> 0) or
     (AStyle.TextColor.B <> 0) then
    textColor := AStyle.TextColor;

  try
    { 表头底色：前 headerRows 行整行；从表头起始并延伸到其后方的合并区同样填满 }
    if AStyle.FillHeader and (headerRows > 0) then
    begin
      SetFillColor(AStyle.HeaderFill.R, AStyle.HeaderFill.G, AStyle.HeaderFill.B);
      DrawRect(X, Y, totalW, rowY[headerRows] - Y, True, False);
      for m := 0 to High(AMerges) do
        if (AMerges[m].Row1 < headerRows) and (AMerges[m].Row2 >= headerRows) then
          DrawRect(X + colX[AMerges[m].Col1], rowY[headerRows],
            colX[AMerges[m].Col2 + 1] - colX[AMerges[m].Col1],
            rowY[AMerges[m].Row2 + 1] - rowY[headerRows], True, False);
      { 标题行（首行）可用独立底色；跨行合并从首行起始时整块沿用标题行底色 }
      if (AStyle.HeaderTitleFill.R <> AStyle.HeaderFill.R) or
         (AStyle.HeaderTitleFill.G <> AStyle.HeaderFill.G) or
         (AStyle.HeaderTitleFill.B <> AStyle.HeaderFill.B) then
      begin
        SetFillColor(AStyle.HeaderTitleFill.R, AStyle.HeaderTitleFill.G,
          AStyle.HeaderTitleFill.B);
        DrawRect(X, Y, totalW, rowY[1] - Y, True, False);
        for m := 0 to High(AMerges) do
          if AMerges[m].Row1 = 0 then
            DrawRect(X + colX[AMerges[m].Col1], rowY[1],
              colX[AMerges[m].Col2 + 1] - colX[AMerges[m].Col1],
              rowY[AMerges[m].Row2 + 1] - rowY[1], True, False);
      end;
    end;

    { 网格：按段绘制，跳过合并区内部线段 }
    SetStrokeColor(AStyle.LineColor.R, AStyle.LineColor.G, AStyle.LineColor.B);
    SetLineWidth(AStyle.LineWidth);
    if AStyle.DrawGrid then
    begin
      for c := 1 to AColCount - 1 do
      begin
        segStart := -1;
        for r := 0 to rowCount do
        begin
          hidden := False;
          if r < rowCount then
            for m := 0 to High(AMerges) do
              if (c > AMerges[m].Col1) and (c <= AMerges[m].Col2) and
                 (r >= AMerges[m].Row1) and (r <= AMerges[m].Row2) then
              begin hidden := True; Break; end;
          if hidden then
          begin
            if segStart >= 0 then
            begin
              DrawLine(X + colX[c], rowY[segStart], X + colX[c], rowY[r]);
              segStart := -1;
            end;
          end
          else if segStart < 0 then segStart := r;
        end;
        if segStart >= 0 then
          DrawLine(X + colX[c], rowY[segStart], X + colX[c], rowY[rowCount]);
      end;
      for r := 1 to rowCount - 1 do
      begin
        segStart := -1;
        for c := 0 to AColCount do
        begin
          hidden := False;
          if c < AColCount then
            for m := 0 to High(AMerges) do
              if (r > AMerges[m].Row1) and (r <= AMerges[m].Row2) and
                 (c >= AMerges[m].Col1) and (c <= AMerges[m].Col2) then
              begin hidden := True; Break; end;
          if hidden then
          begin
            if segStart >= 0 then
            begin
              DrawLine(X + colX[segStart], rowY[r], X + colX[c], rowY[r]);
              segStart := -1;
            end;
          end
          else if segStart < 0 then segStart := c;
        end;
        if segStart >= 0 then
          DrawLine(X + colX[segStart], rowY[r], X + colX[AColCount], rowY[r]);
      end;
    end;
    if AStyle.DrawBorder then
      DrawRect(X, Y, totalW, rowY[rowCount] - Y, False, True);

    { 文字 }
    SetFillColor(textColor.R, textColor.G, textColor.B);
    for r := 0 to rowCount - 1 do
      for c := 0 to AColCount - 1 do
      begin
        cellIdx := r * AColCount + c;
        m := cellMerge[cellIdx];
        if (m >= 0) and ((r <> AMerges[m].Row1) or (c <> AMerges[m].Col1)) then Continue;
        if (Length(wrapped[cellIdx]) = 0) or (wrapped[cellIdx][0] = '') then Continue;
        if (r < headerRows) and AStyle.HeaderBold then
          SetFont(saveFontIndex, saveFontSize, True, saveItalic)
        else
          SetFont(saveFontIndex, saveFontSize, saveBold, saveItalic);
        if r < headerRows then align := AStyle.HeaderAlign else align := AStyle.Align;
        if m >= 0 then
        begin
          colW := colX[AMerges[m].Col2 + 1] - colX[AMerges[m].Col1];
          mergeW := colW;
          mergeH := rowY[AMerges[m].Row2 + 1] - rowY[AMerges[m].Row1];
        end
        else
        begin
          colW := AColWidths[c];
          mergeW := colW;
          mergeH := rowH[r];
        end;
        rowTop := rowY[r];
        blockH := Length(wrapped[cellIdx]) * lineH;
        for j := 0 to High(wrapped[cellIdx]) do
        begin
          s := wrapped[cellIdx][j];
          if s = '' then Continue;
          w := TextWidth(s);
          case align of
            taCenter: tx := X + colX[c] + (mergeW - w) / 2;
            taRight:  tx := X + colX[c] + mergeW - AStyle.Padding - w;
          else
            tx := X + colX[c] + AStyle.Padding;
          end;
          by := rowTop + (mergeH - blockH) / 2 + j * lineH + saveFontSize;
          WriteText(tx, by, s);
          { 表头粗体：PDF 嵌入字体无粗体字形，用微偏移重绘模拟 }
          if (r < headerRows) and AStyle.HeaderBold then
            WriteText(tx + 0.18, by, s);
        end;
      end;
    Result := rowY[rowCount];
  finally
    FFontIndex := saveFontIndex;
    FFontSize := saveFontSize;
    FFontBold := saveBold;
    FFontItalic := saveItalic;
    FStrokeColor := saveStroke;
    FFillColor := saveFill;
    FLineWidth := saveLineWidth;
  end;
end;

{ ---------- 图表 ---------- }

function TPDFWritePage.DrawChart(X,Y,W,H: Double; AKind: TPDFChartKind;
  const ACategories: array of string; const AValues: array of Double;
  const AStyle: TPDFChartStyle): Double;
var
  n, i: Integer;
  vmin, vmax, vrange, span, px, py, pw, ph, labelSize, barW, gap: Double;
  val, bh, xpos, a0, a1, cx, cy, rr, sum, py2: Double;
  colors: array of TPDFRGB;
  savedSize: Double; savedFont: Integer; s: string;
begin
  n := Length(AValues);
  if n=0 then Exit(Y);
  SetLength(colors,n);
  for i:=0 to n-1 do
    colors[i] := PDFColor((AStyle.BarColor.R+i*47)mod 256,
      (AStyle.BarColor.G+i*83)mod 256,(AStyle.BarColor.B+i*131)mod 256);
  savedSize := FFontSize; savedFont := FFontIndex;
  labelSize := AStyle.LabelSize; if labelSize<=0 then labelSize := savedSize;

  if AStyle.ChartTitle<>'' then
  begin
    FFontSize := labelSize*1.4;
    SetFillColor(AStyle.TextColor.R,AStyle.TextColor.G,AStyle.TextColor.B);
    WriteText(X+(W-TextWidth(AStyle.ChartTitle))/2,Y+FFontSize,AStyle.ChartTitle);
  end;

  px := X+labelSize*3+4; py := Y+labelSize*3;
  pw := W-(px-X)-4; ph := H-(py-Y)-labelSize*3;
  if ph<5 then ph:=5;

  vmin := 0; vmax := AValues[0];
  for i:=1 to n-1 do vmax := Max(vmax,AValues[i]);
  vrange := vmax-vmin; if vrange<=0 then vrange:=1;

  if AKind=ckPie then
  begin
    sum := 0;
    for i:=0 to n-1 do sum := sum+Max(0,AValues[i]);
    if sum<=0 then sum:=1;
    cx := px+pw/2; cy := py+ph/2; rr := Min(pw,ph)/2-2;
    a0 := 0;
    for i:=0 to n-1 do
    begin
      val := Max(0,AValues[i]); a1 := a0+val/sum*2*Pi;
      SetFillColor(colors[i].R,colors[i].G,colors[i].B);
      ResetPath; MoveTo(cx,cy);
      LineTo(cx+rr*Cos(a0),cy-rr*Sin(a0));
      while a0<a1 do
      begin
        a0 := a0+0.12; if a0>a1 then a0:=a1;
        LineTo(cx+rr*Cos(a0),cy-rr*Sin(a0));
      end;
      LineTo(cx,cy); FillPath;
    end;
  end
  else
  begin
    if AStyle.ShowGrid then
    begin
      SetStrokeColor(AStyle.GridColor.R,AStyle.GridColor.G,AStyle.GridColor.B);
      SetLineWidth(0.1);
      for i:=0 to 4 do
      begin
        py2 := py+ph*i/4;
        DrawLine(px,py2,px+pw,py2);
        val := vmax-vrange*i/4;
        SetFillColor(AStyle.TextColor.R,AStyle.TextColor.G,AStyle.TextColor.B);
        FFontSize := labelSize;
        WriteText(X,py2+labelSize/2,FormatFloat('0.##',val));
      end;
    end;
    span := pw/n; barW := span*(1-AStyle.BarGapRatio); gap := (span-barW)/2;
    for i:=0 to n-1 do
    begin
      xpos := px+i*span+gap;
      bh := AValues[i]/vrange*ph;
      if AKind=ckBar then
      begin
        SetFillColor(colors[i].R,colors[i].G,colors[i].B);
        DrawRect(xpos,py+ph-bh,barW,bh,True,True);
      end
      else
      begin
        if i>0 then
        begin
          SetStrokeColor(colors[i].R,colors[i].G,colors[i].B);
          SetLineWidth(AStyle.LineWidth);
          DrawLine(px+(i-1)*span+span/2,py+ph-AValues[i-1]/vrange*ph,
                   px+i*span+span/2,py+ph-bh);
        end;
        SetFillColor(colors[i].R,colors[i].G,colors[i].B);
        DrawCircle(px+i*span+span/2,py+ph-bh,0.8,True,False);
      end;
      if i<Length(ACategories) then
      begin
        SetFillColor(AStyle.TextColor.R,AStyle.TextColor.G,AStyle.TextColor.B);
        s := ACategories[i]; FFontSize := labelSize;
        WriteText(px+i*span+(span-TextWidth(s))/2,py+ph+labelSize+1,s);
      end;
    end;
  end;
  FFontSize := savedSize; FFontIndex := savedFont;
  Result := Y+H;
end;
constructor TPDFPages.Create(ADocument: TPDFDocument);
begin
  inherited Create;
  FDocument := ADocument;
  FList := TList.Create;
end;

destructor TPDFPages.Destroy;
var i: Integer;
begin
  for i := 0 to FList.Count - 1 do TObject(FList[i]).Free;
  FList.Free;
  inherited Destroy;
end;

function TPDFPages.GetCount: Integer;
begin Result := FList.Count; end;

function TPDFPages.GetItem(AIndex: Integer): TPDFWritePage;
begin Result := TPDFWritePage(FList[AIndex]); end;

function TPDFPages.AddPage: TPDFWritePage;
begin Result := AddPage(ptA4, poPortrait); end;

function TPDFPages.AddPage(AWidthMM, AHeightMM: Double): TPDFWritePage;
begin
  Result := TPDFWritePage.Create(FDocument, AWidthMM, AHeightMM);
  FList.Add(Result);
end;

function TPDFPages.AddPage(APaper: TPDFPaperType;
  AOrientation: TPDFPageOrientation): TPDFWritePage;
var w, h: Double;
begin
  w := PDFPaperWidthMM(APaper);
  h := PDFPaperHeightMM(APaper);
  if AOrientation = poLandscape then
  begin
    w := PDFPaperWidthMM(APaper);
    h := PDFPaperHeightMM(APaper);
    w := w + h; h := w - h; w := w - h;  // swap
  end;
  Result := AddPage(w, h);
end;

{ ---------------------------------------------------------------------
  线型 / 图形状态 / 水印 / 对象级绘制（对齐 fcl-pdf TPDFPage）
  --------------------------------------------------------------------- }

function TPDFWritePage.GetWaterState(AValue: Double): Integer;
var i, n: Integer;
begin
  for i := 0 to FWaterStates.Count - 1 do
    if Abs(StrToFloatDef(FWaterStates.ValueFromIndex[i], -1) - AValue) < 0.001 then
      Exit(StrToIntDef(FWaterStates.Names[i], 0));
  n := FDocument.AllocObjNum;
  FWaterStates.Add(IntToStr(n) + '=' + NumStr(AValue));
  Result := n;
end;

procedure TPDFWritePage.SetDashPattern(const APattern: array of Double; APhase: Double);
var i: Integer; s: string;
begin
  s := '[';
  for i := 0 to High(APattern) do
  begin
    if i > 0 then s := s + ' ';
    s := s + NumStr(APattern[i]);
  end;
  Emit(s + '] ' + NumStr(APhase) + ' d');
end;

procedure TPDFWritePage.SetLineCapStyle(AStyle: TPDFLineCapStyle);
begin
  case AStyle of
    lcButt: Emit('0 J');
    lcRound: Emit('1 J');
    lcSquare: Emit('2 J');
  end;
end;

procedure TPDFWritePage.SetLineJoinStyle(AStyle: TPDFLineJoinStyle);
begin
  case AStyle of
    ljMiter: Emit('0 j');
    ljRound: Emit('1 j');
    ljBevel: Emit('2 j');
  end;
end;

procedure TPDFWritePage.SetMiterLimit(AMiterLimit: Double);
begin
  if AMiterLimit < 1 then AMiterLimit := 1;
  Emit(NumStr(AMiterLimit) + ' M');
end;

procedure TPDFWritePage.ClipPath;
var i: Integer; s: string;
begin
  if Length(FPathOps)=0 then Exit;
  s := '';
  for i:=0 to High(FPathOps) do
    with FPathOps[i] do
      case Kind of
        poMove: s:=s+NumStr(P1.X)+' '+NumStr(P1.Y)+' m ';
        poLine: s:=s+NumStr(P1.X)+' '+NumStr(P1.Y)+' l ';
        poCubic: s:=s+NumStr(P1.X)+' '+NumStr(P1.Y)+' '+NumStr(P2.X)+' '+NumStr(P2.Y)+' '+NumStr(P3.X)+' '+NumStr(P3.Y)+' c ';
        poClose: s:=s+'h ';
      end;
  Emit(s+'W N');
  ResetPath;
end;

procedure TPDFWritePage.ClipPathEvenOdd;
var i: Integer; s: string;
begin
  if Length(FPathOps)=0 then Exit;
  s := '';
  for i:=0 to High(FPathOps) do
    with FPathOps[i] do
      case Kind of
        poMove: s:=s+NumStr(P1.X)+' '+NumStr(P1.Y)+' m ';
        poLine: s:=s+NumStr(P1.X)+' '+NumStr(P1.Y)+' l ';
        poCubic: s:=s+NumStr(P1.X)+' '+NumStr(P1.Y)+' '+NumStr(P2.X)+' '+NumStr(P2.Y)+' '+NumStr(P3.X)+' '+NumStr(P3.Y)+' c ';
        poClose: s:=s+'h ';
      end;
  Emit(s+'W* N');
  ResetPath;
end;

procedure TPDFWritePage.PushGraphicsStack;
begin
  Emit('q');
end;

procedure TPDFWritePage.PopGraphicsStack;
begin
  Emit('Q');
end;

procedure TPDFWritePage.ConcatMatrix(A, B, C, D, E, F: Double);
begin
  Emit(NumStr(A)+' '+NumStr(B)+' '+NumStr(C)+' '+NumStr(D)+' '+
    NumStr(E)+' '+NumStr(F)+' cm');
end;

procedure TPDFWritePage.WriteRawContent(const AContent: string);
begin
  if AContent <> '' then Emit(AContent);
end;

procedure TPDFWritePage.DrawWatermark(const AText: string;
  const AStyle: TPDFWatermarkStyle);
var
  Item: TPDFFontItem;
  S, W, Rad, CosA, SinA: Double;
  LowY, HighY, MinRX, MaxRX, MinRY, MaxRY, Wp, Hp: Double;
  SpX, SpY, CX, CY, RX, RY, BX, BY, Alpha, SaveSize: Double;
  GSName: string;
  IsCID: Boolean;

  procedure AddCorner(AX, AY: Double);
  var x2, y2: Double;
  begin
    x2 := CosA * AX - SinA * AY;
    y2 := SinA * AX + CosA * AY;
    if x2 < MinRX then MinRX := x2;
    if x2 > MaxRX then MaxRX := x2;
    if y2 < MinRY then MinRY := y2;
    if y2 > MaxRY then MaxRY := y2;
  end;

  procedure EmitAt(ACX, ACY: Double);
  var
    cps: array of LongWord;
    txtBuf: RawByteString;
    k: Integer;
  begin
    RX := CosA * (W / 2) - SinA * ((LowY + HighY) / 2);
    RY := SinA * (W / 2) + CosA * ((LowY + HighY) / 2);
    BX := ACX - RX;
    BY := ACY - RY;
    EmitTop('q');
    EmitTop(NumStr(CosA)+' '+NumStr(SinA)+' '+NumStr(-SinA)+' '+NumStr(CosA)+
      ' '+NumStr(BX)+' '+NumStr(BY)+' cm');
    EmitTop('/'+GSName+' gs');
    EmitTop('BT');
    EmitTop('/F'+IntToStr(FFontIndex)+' '+NumStr(S)+' Tf');
    EmitTop(NumStr(AStyle.Color.R/255)+' '+NumStr(AStyle.Color.G/255)+' '+
      NumStr(AStyle.Color.B/255)+' rg');
    EmitTop('1 0 0 -1 0 0 Tm');
    if IsCID then
      EmitTop('<'+BytesToHex(UTF16BE(AText))+'> Tj')
    else
    begin
      { 标准字体：与 WriteText 一致，仅 Latin-1 可直接编码，其余转 '?'，
        避免把 UTF-8 中文字节原样写出导致 PDF 阅读器显示为乱码 }
      cps := UTF8ToCodePoints(AText);
      txtBuf := '';
      for k := 0 to High(cps) do
        if cps[k] < 256 then txtBuf := txtBuf + AnsiChar(Byte(cps[k]))
        else txtBuf := txtBuf + '?';
      EmitTop('('+PDFEscapeStr(txtBuf)+') Tj');
    end;
    EmitTop('ET');
    EmitTop('Q');
  end;

begin
  if AText = '' then Exit;
  if (FFontIndex < 0) or (FFontIndex >= FDocument.FontCount) then
    raise EPDFWriterError.Create('尚未设置字体，请先调用 SetFont');
  if AStyle.FontSize <= 0 then
    raise EPDFWriterError.CreateFmt('水印字号无效: %s', [NumStr(AStyle.FontSize)]);
  Alpha := EnsureRange(AStyle.Opacity, 0, 1);
  if Alpha <= 0 then Exit;
  GSName := 'GS' + IntToStr(GetWaterState(Alpha));

  Item := TPDFFontItem(FDocument.FFonts[FFontIndex]);
  Item.MarkUsedText(AText);
  IsCID := not Item.IsStandard;
  S := AStyle.FontSize;
  SaveSize := FFontSize;
  FFontSize := S;
  W := TextWidth(AText);
  FFontSize := SaveSize;
  LowY := -S; HighY := S * 0.3;
  Rad := DegToRad(AStyle.Angle);
  CosA := Cos(Rad); SinA := Sin(Rad);
  MinRX := 1E30; MaxRX := -1E30; MinRY := 1E30; MaxRY := -1E30;
  AddCorner(0, LowY); AddCorner(W, LowY);
  AddCorner(W, HighY); AddCorner(0, HighY);
  Wp := MaxRX - MinRX; Hp := MaxRY - MinRY;
  if Wp < 0.001 then Wp := 0.001;
  if Hp < 0.001 then Hp := 0.001;

  if AStyle.Tile then
  begin
    if AStyle.SpacingX > 0 then SpX := AStyle.SpacingX else SpX := Wp + 20;
    if AStyle.SpacingY > 0 then SpY := AStyle.SpacingY else SpY := Hp + 20;
    if SpX < 1 then SpX := 1;
    if SpY < 1 then SpY := 1;
    CY := -Hp / 2;
    while CY <= FHeight + Hp / 2 do
    begin
      CX := -Wp / 2;
      while CX <= FWidth + Wp / 2 do
      begin
        EmitAt(CX, CY);
        CX := CX + SpX;
      end;
      CY := CY + SpY;
    end;
  end
  else
    EmitAt(FWidth / 2, FHeight / 2);
end;

procedure TPDFWritePage.DrawWatermark(const AText: string);
begin
  DrawWatermark(AText, PDFDefaultWatermarkStyle);
end;

procedure TPDFWritePage.DrawForm(AIndex: Integer);
begin
  if (AIndex < 0) or (AIndex >= FDocument.ExtraObjectCount) then
    raise EPDFWriterError.CreateFmt('表单索引越界: %d', [AIndex]);
  Emit('/Fm' + IntToStr(AIndex) + ' Do');
end;

procedure TPDFWritePage.DrawForm(AIndex: Integer; X, Y, W, H: Double);
var obj: TPDFExtraObject; sx, sy: Double;
begin
  if (AIndex < 0) or (AIndex >= FDocument.ExtraObjectCount) then
    raise EPDFWriterError.CreateFmt('表单索引越界: %d', [AIndex]);
  obj := TPDFExtraObject(FDocument.FExtraObjects[AIndex]);
  if obj.Kind <> eoForm then
    raise EPDFWriterError.CreateFmt('资源 %d 不是表单 XObject', [AIndex]);
  sx := 1; sy := 1;
  if obj.WidthMM > 0 then sx := W / obj.WidthMM;
  if obj.HeightMM > 0 then sy := H / obj.HeightMM;
  Emit('q');
  Emit(NumStr(sx)+' 0 0 '+NumStr(sy)+' '+NumStr(X)+' '+NumStr(Y)+' cm');
  Emit('/Fm' + IntToStr(AIndex) + ' Do');
  Emit('Q');
end;

procedure TPDFWritePage.PaintShading(AIndex: Integer);
begin
  if (AIndex < 0) or (AIndex >= FDocument.ExtraObjectCount) then
    raise EPDFWriterError.CreateFmt('阴影索引越界: %d', [AIndex]);
  Emit('/Sh' + IntToStr(AIndex) + ' sh');
end;

function TPDFWritePage.SetPatternFill(AIndex: Integer): Boolean;
begin
  Result := (AIndex >= 0) and (AIndex < FDocument.ExtraObjectCount);
  if Result then
    Emit('/Pattern cs /P' + IntToStr(AIndex) + ' scn');
end;

function TPDFWritePage.AddTextAnnotation(X, Y, W, H: Double;
  const AContents: string): Integer;
var obj: TPDFExtraObject;
begin
  obj := TPDFExtraObject.Create;
  obj.Kind := eoTextAnnotation;
  obj.Data := '<< /Type /Annot /Subtype /Text /Rect ['+
    NumStr(X*MM_TO_PT)+' '+NumStr((FHeight-Y-H)*MM_TO_PT)+' '+
    NumStr((X+W)*MM_TO_PT)+' '+NumStr((FHeight-Y)*MM_TO_PT)+']'+
    ' /Contents '+PDFDictStr(AContents)+' /C [1 0.8 0] /Name /Note >>';
  Result := FDocument.FExtraObjects.Add(obj);
  FAnnotObjNums.Add(IntToStr(Result));
end;

{ =====================================================================
  TPDFDocument
  ===================================================================== }

constructor TPDFDocument.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FFonts := TList.Create;
  FPages := TPDFPages.Create(Self);
  FImages := TPDFImages.Create(Self);
  FObjects := TStringList.Create;
  FExtraObjects := TList.Create;
  FNextObjNum := 3;   // 1=Catalog 2=Pages 3=Info 为固定保留对象号
  FTitle := ''; FAuthor := ''; FSubject := ''; FKeywords := '';
  FCreator := 'PDFWriter (pure FPC)';
  RegisterStandardFonts;
end;

destructor TPDFDocument.Destroy;
var i: Integer;
begin
  for i := 0 to FExtraObjects.Count - 1 do
    TObject(FExtraObjects[i]).Free;
  FExtraObjects.Free;
  FObjects.Free;
  FImages.Free;
  FPages.Free;
  for i := 0 to FFonts.Count - 1 do TObject(FFonts[i]).Free;
  FFonts.Free;
  inherited Destroy;
end;

function TPDFDocument.AllocObjNum: Integer;
begin
  Inc(FNextObjNum);
  Result := FNextObjNum;
end;

function TPDFDocument.GetPageCount: Integer;
begin Result := FPages.Count; end;

function TPDFDocument.RegisterStandardFonts: Integer;
var i: Integer;
  it: TPDFFontItem;
begin
  for i := 0 to High(StdFontNames) do
  begin
    it := TPDFFontItem.Create;
    it.FamilyName := StdFontNames[i];
    it.Name := StdFontNames[i];
    it.IsStandard := True;
    it.ObjNum := AllocObjNum;
    FFonts.Add(it);
  end;
  Result := FFonts.Count;
end;

function TPDFDocument.FindFontIndexByName(const AName: string): Integer;
var i: Integer;
  n, fn: string;
begin
  Result := -1;
  n := LowerCase(Trim(AName));
  for i := 0 to FFonts.Count - 1 do
  begin
    fn := LowerCase(TPDFFontItem(FFonts[i]).FamilyName);
    if (fn = n) or
       (ChangeFileExt(fn, '') = ChangeFileExt(n, '')) or
       (ExtractFileName(fn) = ExtractFileName(n)) then
      Exit(i);
  end;
end;

function TPDFDocument.AddFont(const AName, AFontFile: string;
  ASubset: Boolean): Integer;
var
  it: TPDFFontItem;
  FS: TFileStream;
  base, ext: string;
  i: Integer;
begin
  Result := FindFontIndexByName(AName);
  if Result >= 0 then Exit;
  it := TPDFFontItem.Create;
  it.Subset := ASubset;
  if (AName <> '') and FileExists(AName) then
  begin
    it.SourceFile := AName;
    base := ChangeFileExt(ExtractFileName(AName), '');
  end
  else
  begin
    it.SourceFile := AFontFile;
    if AName <> '' then base := AName
    else base := ChangeFileExt(ExtractFileName(AFontFile), '');
  end;
  it.FamilyName := base;
  { PDF BaseFont 名必须是 ASCII 且无空格 }
  it.Name := '';
  for i := 1 to Length(base) do
    if (base[i] >= 'A') and (base[i] <= 'Z') or
       (base[i] >= 'a') and (base[i] <= 'z') or
       (base[i] >= '0') and (base[i] <= '9') then
      it.Name := it.Name + base[i]
    else if base[i] = ' ' then
      it.Name := it.Name + '';
  if it.Name = '' then it.Name := 'Font' + IntToStr(FFonts.Count);
  if Length(it.Name) > 6 then it.Name := Copy(it.Name, 1, 6) + '+' + it.Name;

  if (it.SourceFile <> '') and FileExists(it.SourceFile) then
  begin
    FS := TFileStream.Create(it.SourceFile, fmOpenRead or fmShareDenyNone);
    try
      SetLength(it.Data, FS.Size);
      if FS.Size > 0 then FS.ReadBuffer(it.Data[1], FS.Size);
    finally
      FS.Free;
    end;
    it.IsStandard := False;
  end
  else
    it.IsStandard := True;   // 无字体文件：退化为 Type1 标准字体

  it.ObjNum := AllocObjNum;
  it.DescObjNum := AllocObjNum;
  it.FileObjNum := AllocObjNum;
  it.ToUnicodeObjNum := AllocObjNum;
  Result := FFonts.Add(it);
end;

function TPDFDocument.FontIndexOf(const AName: string): Integer;
begin Result := FindFontIndexByName(AName); end;

function TPDFDocument.FontCount: Integer;
begin Result := FFonts.Count; end;

function TPDFDocument.AddPage: TPDFWritePage;
begin Result := FPages.AddPage; end;

function TPDFDocument.AddPage(AWidthMM, AHeightMM: Double): TPDFWritePage;
begin Result := FPages.AddPage(AWidthMM, AHeightMM); end;

function TPDFDocument.AddPage(APaper: TPDFPaperType;
  AOrientation: TPDFPageOrientation): TPDFWritePage;
begin Result := FPages.AddPage(APaper, AOrientation); end;

procedure TPDFDocument.StartDocument;
var i: Integer;
begin
  for i := 0 to FPages.Count - 1 do TObject(FPages[i]).Free;
  FPages.FList.Clear;
  for i := 0 to FImages.Count - 1 do TObject(FImages[i]).Free;
  FImages.FList.Clear;
  for i := 0 to FFonts.Count - 1 do TObject(FFonts[i]).Free;
  FFonts.Clear;
  for i := 0 to FExtraObjects.Count - 1 do TObject(FExtraObjects[i]).Free;
  FExtraObjects.Clear;
  FObjects.Clear;
  FNextObjNum := 3;
  RegisterStandardFonts;
end;

function TPDFDocument.AddFormXObject(AWidthMM, AHeightMM: Double;
  const AContent: string): Integer;
var obj: TPDFExtraObject; compressed: RawByteString;
begin
  obj := TPDFExtraObject.Create;
  obj.Kind := eoForm;
  obj.WidthMM := AWidthMM; obj.HeightMM := AHeightMM;
  compressed := Deflate(FormatFloat('0.######', MM_TO_PT)+' 0 0 -'+
    FormatFloat('0.######', MM_TO_PT)+' 0 '+NumStr(AHeightMM*MM_TO_PT)+#10+AContent);
  obj.Data := '<< /Type /XObject /Subtype /Form /BBox [0 0 '+
    NumStr(AWidthMM)+' '+NumStr(AHeightMM)+'] /Resources << >> /Length '+
    IntToStr(Length(compressed))+' /Filter /FlateDecode >>'#10'stream'#10+
    compressed+#10'endstream';
  Result := FExtraObjects.Add(obj);
end;

function TPDFDocument.AddAxialShading(X1, Y1, X2, Y2: Double;
  const AColor1, AColor2: TPDFRGB): Integer;
var obj: TPDFExtraObject; fn: string;
begin
  obj := TPDFExtraObject.Create;
  obj.Kind := eoAxialShading;
  fn := '<< /FunctionType 2 /Domain [0 1] /C0 ['+
    NumStr(AColor1.R/255)+' '+NumStr(AColor1.G/255)+' '+NumStr(AColor1.B/255)+
    '] /C1 ['+NumStr(AColor2.R/255)+' '+NumStr(AColor2.G/255)+' '+
    NumStr(AColor2.B/255)+'] /N 1 >>';
  obj.Data := '<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords ['+
    NumStr(X1)+' '+NumStr(Y1)+' '+NumStr(X2)+' '+NumStr(Y2)+'] /Function '+
    fn+' /Extend [true true] >>';
  Result := FExtraObjects.Add(obj);
end;

function TPDFDocument.AddRadialShading(CX1, CY1, R1, CX2, CY2, R2: Double;
  const AColor1, AColor2: TPDFRGB): Integer;
var obj: TPDFExtraObject; fn: string;
begin
  obj := TPDFExtraObject.Create;
  obj.Kind := eoRadialShading;
  fn := '<< /FunctionType 2 /Domain [0 1] /C0 ['+
    NumStr(AColor1.R/255)+' '+NumStr(AColor1.G/255)+' '+NumStr(AColor1.B/255)+
    '] /C1 ['+NumStr(AColor2.R/255)+' '+NumStr(AColor2.G/255)+' '+
    NumStr(AColor2.B/255)+'] /N 1 >>';
  obj.Data := '<< /ShadingType 3 /ColorSpace /DeviceRGB /Coords ['+
    NumStr(CX1)+' '+NumStr(CY1)+' '+NumStr(R1)+' '+NumStr(CX2)+' '+
    NumStr(CY2)+' '+NumStr(R2)+'] /Function '+fn+' /Extend [true true] >>';
  Result := FExtraObjects.Add(obj);
end;

function TPDFDocument.AddTilingPattern(AWidthMM, AHeightMM, XStepMM, YStepMM: Double;
  const AContent: string): Integer;
var obj: TPDFExtraObject; compressed: RawByteString;
begin
  obj := TPDFExtraObject.Create;
  obj.Kind := eoTilingPattern;
  obj.WidthMM := AWidthMM; obj.HeightMM := AHeightMM;
  compressed := Deflate(FormatFloat('0.######', MM_TO_PT)+' 0 0 -'+
    FormatFloat('0.######', MM_TO_PT)+' 0 '+NumStr(AHeightMM*MM_TO_PT)+#10+AContent);
  obj.Data := '<< /Type /Pattern /PatternType 1 /PaintType 1 /TilingType 1'+
    ' /BBox [0 0 '+NumStr(AWidthMM)+' '+NumStr(AHeightMM)+'] /XStep '+
    NumStr(XStepMM)+' /YStep '+NumStr(YStepMM)+' /Resources << >> /Length '+
    IntToStr(Length(compressed))+' /Filter /FlateDecode >>'#10'stream'#10+
    compressed+#10'endstream';
  Result := FExtraObjects.Add(obj);
end;

function TPDFDocument.ExtraObjectCount: Integer;
begin
  Result := FExtraObjects.Count;
end;

{ ---------- 写出 ---------- }

{ 生成 ToUnicode CMap }
function MakeToUnicodeCMap(const AMap: TCPGIDPairs): RawByteString;
var
  i: Integer;
  body: RawByteString;
begin
  body := '';
  for i := 0 to High(AMap) do
    if AMap[i].CodePoint <= $FFFF then
      body := body + Format('<%4.4X> <%4.4X>'#10, [AMap[i].GID, AMap[i].CodePoint])
    else
      body := body + Format('<%4.4X> <%8.8X>'#10, [AMap[i].GID, AMap[i].CodePoint]);
  Result :=
    '/CIDInit /ProcSet findresource begin'#10 +
    '12 dict begin'#10 + 'begincmap'#10 +
    '/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def'#10 +
    '/CMapName /Adobe-Identity-UCS def'#10 +
    '/CMapType 2 def'#10 +
    '1 begincodespacerange'#10 + '<0000> <FFFF>'#10 + 'endcodespacerange'#10 +
    Format('%d beginbfchar'#10, [Length(AMap)]) + body +
    'endbfchar'#10 + 'endcmap'#10 +
    'CMapName currentdict /CMap defineresource pop'#10 + 'end'#10 + 'end'#10;
end;

{ ---------- TTF hmtx 字形宽度读取（用于 PDF /W 数组） ----------
  以下偏移均为 0 基（相对 sfnt 文件首字节）。 }
function TTFBE16(const D: RawByteString; O: Integer): Word;
begin
  Result := 0;
  if (O < 0) or (O + 1 >= Length(D)) then Exit;
  Result := (Byte(D[O+1]) shl 8) or Byte(D[O+2]);
end;

function TTFFindTable(const D: RawByteString; const ATag: RawByteString): Integer;
var n, i, off: Integer;
begin
  Result := -1;
  if Length(D) < 12 then Exit;
  n := TTFBE16(D, 4);                 // numTables 在 0 基偏移 4
  for i := 0 to n-1 do
  begin
    off := 12 + i*16;                 // 表记录起点（0 基）
    if off + 16 > Length(D) then Break;
    if Copy(D, off+1, 4) = ATag then
      Exit((Byte(D[off+9]) shl 24) or (Byte(D[off+10]) shl 16) or
           (Byte(D[off+11]) shl 8) or Byte(D[off+12]));  // offset 字段（0 基）
  end;
end;

{ 返回每个 GID 的宽度，单位为 PDF 文本空间千分比（1/1000 em）。
  失败时返回空数组，由调用方回退到固定宽度。 }
function TTFGlyphWidths(const D: RawByteString): TIntArray;
var
  headO, hheaO, hmtxO, maxpO: Integer;
  upem, numGlyphs, numHMetrics, i, advOff, adv: Integer;
begin
  SetLength(Result, 0);
  headO  := TTFFindTable(D, 'head');
  hheaO  := TTFFindTable(D, 'hhea');
  hmtxO  := TTFFindTable(D, 'hmtx');
  maxpO  := TTFFindTable(D, 'maxp');
  if (headO<0) or (hheaO<0) or (hmtxO<0) or (maxpO<0) then Exit;
  upem := TTFBE16(D, headO+18);
  if upem = 0 then upem := 1000;
  numGlyphs := TTFBE16(D, maxpO+4);
  numHMetrics := TTFBE16(D, hheaO+34);
  if (numGlyphs<1) or (numHMetrics<1) then Exit;
  if numHMetrics > numGlyphs then numHMetrics := numGlyphs;
  SetLength(Result, numGlyphs);
  for i := 0 to numGlyphs-1 do
  begin
    if i < numHMetrics then advOff := hmtxO + i*4
    else advOff := hmtxO + (numHMetrics-1)*4;
    adv := TTFBE16(D, advOff);
    Result[i] := Round(adv * 1000 / upem);
    if Result[i] < 1 then Result[i] := 1;
  end;
end;

{ 从内容流中收集所有 <hex> Tj 的 UTF-16BE 码点，供字体子集化 }
{ 从 Tf 算子解析字体索引 /F<n> }
function FontIndexFromTf(const ALn: string; ADocument: TPDFDocument): Integer;
var p, j: Integer; name: string;
begin
  Result := -1;
  if (Pos(' Tf', ALn)=0) or (Pos('/F', ALn)<>1) then Exit;
  p := Pos(' ', ALn);
  if p<3 then Exit;
  name := Copy(ALn, 3, p-3);
  if not TryStrToInt(name, Result) then Result := -1;
  if (Result<0) or (Result>=ADocument.FontCount) then Result := -1;
end;

{ 从内容流收集码点（供子集化） }
procedure CollectUsedCodePoints(ADocument: TPDFDocument);
var pi, li, k, fi: Integer; ln, hex: string;
    cps: array of LongWord; it: TPDFFontItem;
begin
  for fi:=0 to ADocument.FontCount-1 do
    TPDFFontItem(ADocument.FFonts[fi]).GIDMap.Clear;
  for pi:=0 to ADocument.PageCount-1 do
  begin
    for li:=0 to ADocument.Pages[pi].FTopContent.Count-1 do
    begin
      ln := ADocument.Pages[pi].FTopContent[li];
      fi := FontIndexFromTf(ln, ADocument);
      if fi<0 then Continue;
      it := TPDFFontItem(ADocument.FFonts[fi]);
      if it.IsStandard then Continue;
      if (Pos('<',ln)>0) and (Pos('> Tj',ln)>0) then
      begin
        hex := Copy(ln,Pos('<',ln)+1,Pos('>',ln)-Pos('<',ln)-1);
        SetLength(cps,Length(hex) div 4);
        for k:=0 to High(cps) do cps[k] := StrToInt('$'+Copy(hex,k*4+1,4));
        for k:=0 to High(cps) do it.MarkUsedCodepoint(cps[k]);
      end;
    end;
    for li:=0 to ADocument.Pages[pi].FContent.Count-1 do
    begin
      ln := ADocument.Pages[pi].FContent[li];
      fi := FontIndexFromTf(ln, ADocument);
      if fi<0 then Continue;
      it := TPDFFontItem(ADocument.FFonts[fi]);
      if it.IsStandard then Continue;
      if (Pos('<',ln)>0) and (Pos('> Tj',ln)>0) then
      begin
        hex := Copy(ln,Pos('<',ln)+1,Pos('>',ln)-Pos('<',ln)-1);
        SetLength(cps,Length(hex) div 4);
        for k:=0 to High(cps) do cps[k] := StrToInt('$'+Copy(hex,k*4+1,4));
        for k:=0 to High(cps) do it.MarkUsedCodepoint(cps[k]);
      end;
    end;
  end;
end;

{ 内容流替换：UTF16BE -> CID(GID)
  注意：Tf 与 Tj 通常位于不同行，必须以「当前字体」状态贯穿扫描，
  不能只在 Tj 行上调用 FontIndexFromTf（那样永远返回 -1）。 }
function MapContentGIDs(const AContent: TStringList; ADocument: TPDFDocument): TStringList;
var i, k, fi, curFont: Integer; ln, hex, s: string;
    cps: array of LongWord; it: TPDFFontItem; gid: Integer;
begin
  Result := TStringList.Create;
  curFont := -1;
  for i:=0 to AContent.Count-1 do
  begin
    ln := AContent[i];
    fi := FontIndexFromTf(ln, ADocument);
    if fi>=0 then curFont := fi;
    if (curFont<0) or (Pos('<',ln)=0) or (Pos('> Tj',ln)=0) then
    begin
      Result.Add(ln); Continue;
    end;
    it := TPDFFontItem(ADocument.FFonts[curFont]);
    if it.IsStandard then
    begin
      Result.Add(ln); Continue;
    end;
    hex := Copy(ln,Pos('<',ln)+1,Pos('>',ln)-Pos('<',ln)-1);
    SetLength(cps,Length(hex) div 4);
    for k:=0 to High(cps) do cps[k] := StrToInt('$'+Copy(hex,k*4+1,4));
    s := '';
    for k:=0 to High(cps) do
    begin
      gid := StrToIntDef(it.GIDMap.Values[IntToStr(cps[k])],0);
      s := s+Format('%.4X',[gid]);
    end;
    ln := Copy(ln,1,Pos('<',ln)-1)+'<'+s+Copy(ln,Pos('>',ln),MaxInt);
    Result.Add(ln);
  end;
end;

procedure TPDFDocument.SaveToStream(AStream: TStream);
const Header = '%PDF-1.4'#10'%'#$E2#$E3#$CF#$D3#10;
var
  i, j, pi, li, nobj, xrefOff, cidObj, n: Integer;
  s, dict, xo, gs, sh, pt, ann: string;
  objs: array of RawByteString;
  offsets: array of LongWord;
  it: TPDFFontItem;
  img: TPDFImageItem;
  eo: TPDFExtraObject;
  page: TPDFWritePage;
  mapped: TStringList;
  cps: array of LongWord;
  amap: TCPGIDPairs;
  fontData, compressed: RawByteString;
  content: RawByteString;
  wStr: string;
  gw: TIntArray;
  gid, w: Integer;
begin
  { 分配页/图片对象号 }
  for pi:=0 to PageCount-1 do
  begin
    page := Pages[pi];
    if page.FPageObjNum=0 then page.FPageObjNum := AllocObjNum;
    if page.FContentObjNum=0 then page.FContentObjNum := AllocObjNum;
  end;
  for i:=0 to FImages.Count-1 do
  begin
    img := TPDFImageItem(FImages[i]);
    if img.ObjNum=0 then img.ObjNum := AllocObjNum;
  end;

  { 每个嵌入字体额外分配 CIDFont 对象号 }
  for i:=0 to FFonts.Count-1 do
  begin
    it := TPDFFontItem(FFonts[i]);
    if not it.IsStandard then
      if it.ExtraObjNum=0 then it.ExtraObjNum := AllocObjNum;
  end;

  { 额外资源对象号（表单/阴影/图案/注释）与水印 ExtGState 对象号 }
  for i:=0 to FExtraObjects.Count-1 do
  begin
    eo := TPDFExtraObject(FExtraObjects[i]);
    if eo.ObjNum=0 then eo.ObjNum := AllocObjNum;
  end;
  for pi:=0 to PageCount-1 do
    for i:=0 to Pages[pi].FWaterStates.Count-1 do
      if StrToIntDef(Pages[pi].FWaterStates.Names[i],0)=0 then
      begin
        n := AllocObjNum;
        Pages[pi].FWaterStates[i] := IntToStr(n)+'='+
          Pages[pi].FWaterStates.ValueFromIndex[i];
      end;

  nobj := FNextObjNum;
  SetLength(objs, nobj+1);
  SetLength(offsets, nobj+1);

  { 收集码点 + 子集化 }
  CollectUsedCodePoints(Self);
  for i:=0 to FFonts.Count-1 do
  begin
    it := TPDFFontItem(FFonts[i]);
    if it.IsStandard then Continue;
    SetLength(cps,0);
    for j:=0 to it.UsedCPs.Count-1 do
    begin SetLength(cps,Length(cps)+1); cps[High(cps)]:=StrToInt(it.UsedCPs[j]); end;
    fontData := it.Data;
    if it.Subset and (it.Data<>'') then
    begin
      fontData := SubsetTrueTypeFont(it.Data,cps,amap);
      if Length(amap)>0 then
        for j:=0 to High(amap) do
          it.GIDMap.Values[IntToStr(amap[j].CodePoint)] := IntToStr(amap[j].GID);
    end;
    if it.GIDMap.Count=0 then
      for j:=0 to High(cps) do
        it.GIDMap.Values[IntToStr(cps[j])] := IntToStr(cps[j]);
    it.Data := fontData;
  end;

  { 字体对象 }
  for i:=0 to FFonts.Count-1 do
  begin
    it := TPDFFontItem(FFonts[i]);
    if it.IsStandard then
    begin
      objs[it.ObjNum] := '<< /Type /Font /Subtype /Type1 /BaseFont /'+it.Name+
        ' /Encoding /WinAnsiEncoding >>';
      Continue;
    end;
    compressed := Deflate(it.Data);
    objs[it.FileObjNum] := Format('<< /Length %d /Filter /FlateDecode /Length1 %d >>'#10'stream'#10,
      [Length(compressed),Length(it.Data)])+compressed+#10'endstream';
    objs[it.DescObjNum] := '<< /Type /FontDescriptor /FontName /'+it.Name+
      ' /Flags 4 /FontBBox [-100 -200 1100 1000] /ItalicAngle 0'+
      ' /Ascent 800 /Descent -200 /CapHeight 700 /StemV 80'+
      ' /FontFile2 '+IntToStr(it.FileObjNum)+' 0 R >>';
    amap := nil;
    for j:=0 to it.GIDMap.Count-1 do
    begin
      SetLength(amap,Length(amap)+1);
      amap[High(amap)].CodePoint := StrToInt(it.GIDMap.Names[j]);
      amap[High(amap)].GID := StrToInt(it.GIDMap.ValueFromIndex[j]);
    end;
    compressed := Deflate(MakeToUnicodeCMap(amap));
    objs[it.ToUnicodeObjNum] := Format('<< /Length %d /Filter /FlateDecode >>'#10'stream'#10,
      [Length(compressed)])+compressed+#10'endstream';
    wStr := '';
    if it.GIDMap.Count>0 then
    begin
      { 用字体 hmtx 的真实 advance width 写 /W，避免所有字形等宽导致字间距失真 }
      gw := TTFGlyphWidths(it.Data);
      wStr := '/W [';
      for j:=0 to it.GIDMap.Count-1 do
      begin
        gid := StrToIntDef(it.GIDMap.ValueFromIndex[j], 0);
        w := 800;
        if (gid>=0) and (gid<Length(gw)) then w := gw[gid];
        wStr := wStr+IntToStr(gid)+' ['+IntToStr(w)+'] ';
      end;
      wStr := wStr+']';
    end;
    objs[it.ExtraObjNum] := '<< /Type /Font /Subtype /CIDFontType2 /BaseFont /'+it.Name+
      ' /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >>'+
      ' /FontDescriptor '+IntToStr(it.DescObjNum)+' 0 R /CIDToGIDMap /Identity /DW 1000 '+wStr+' >>';
    objs[it.ObjNum] := '<< /Type /Font /Subtype /Type0 /BaseFont /'+it.Name+
      ' /Encoding /Identity-H /DescendantFonts ['+IntToStr(it.ExtraObjNum)+' 0 R]'+
      ' /ToUnicode '+IntToStr(it.ToUnicodeObjNum)+' 0 R >>';
  end;

  { 图片对象 }
  for i:=0 to FImages.Count-1 do
  begin
    img := TPDFImageItem(FImages[i]);
    if img.Filter='DCTDecode' then compressed := img.Data
    else compressed := Deflate(img.Data);
    dict := '<< /Type /XObject /Subtype /Image /Width '+IntToStr(img.WidthPx)+
      ' /Height '+IntToStr(img.HeightPx)+' /ColorSpace /'+img.ColorSpace+
      ' /BitsPerComponent '+IntToStr(img.Bits)+' /Filter /'+img.Filter+
      ' /Length '+IntToStr(Length(compressed))+' >>'#10'stream'#10;
    objs[img.ObjNum] := dict+compressed+#10'endstream';
  end;

  { 额外资源对象数据 }
  for i:=0 to FExtraObjects.Count-1 do
  begin
    eo := TPDFExtraObject(FExtraObjects[i]);
    objs[eo.ObjNum] := eo.Data;
  end;

  { 页对象与内容流 }
  for pi:=0 to PageCount-1 do
  begin
    page := Pages[pi];
    content := FormatFloat('0.######',MM_TO_PT)+' 0 0 -'+FormatFloat('0.######',MM_TO_PT)+
      ' 0 '+FormatFloat('0.##',page.Height*MM_TO_PT)+' cm'#10;
    mapped := MapContentGIDs(page.FContent,Self);
    try
      for li:=0 to mapped.Count-1 do content := content+mapped[li]+#10;
    finally mapped.Free; end;
    { 顶层内容（水印）始终追加在正文之后，保证不被正文遮挡 }
    mapped := MapContentGIDs(page.FTopContent,Self);
    try
      for li:=0 to mapped.Count-1 do content := content+mapped[li]+#10;
      compressed := Deflate(content);
      objs[page.FContentObjNum] := Format('<< /Length %d /Filter /FlateDecode >>'#10'stream'#10,
        [Length(compressed)])+compressed+#10'endstream';
    finally mapped.Free; end;
    s := '/Font << ';
    for i:=0 to FFonts.Count-1 do
      s := s+'/F'+IntToStr(i)+' '+IntToStr(TPDFFontItem(FFonts[i]).ObjNum)+' 0 R ';
    s := s+'>>';
    { XObject：图片 + 表单 XObject }
    xo := '';
    for i:=0 to FImages.Count-1 do
      xo := xo+'/Im'+IntToStr(i)+' '+IntToStr(TPDFImageItem(FImages[i]).ObjNum)+' 0 R ';
    for i:=0 to FExtraObjects.Count-1 do
      if TPDFExtraObject(FExtraObjects[i]).Kind=eoForm then
        xo := xo+'/Fm'+IntToStr(i)+' '+IntToStr(TPDFExtraObject(FExtraObjects[i]).ObjNum)+' 0 R ';
    if xo<>'' then s := s+' /XObject << '+xo+'>>';
    { 水印 ExtGState }
    gs := '';
    for i:=0 to page.FWaterStates.Count-1 do
    begin
      n := StrToIntDef(page.FWaterStates.Names[i],0);
      if n<>0 then
      begin
        gs := gs+'/GS'+IntToStr(n)+' '+IntToStr(n)+' 0 R ';
        objs[n] := '<< /Type /ExtGState /ca '+page.FWaterStates.ValueFromIndex[i]+
          ' /CA '+page.FWaterStates.ValueFromIndex[i]+' >>';
      end;
    end;
    if gs<>'' then s := s+' /ExtGState << '+gs+'>>';
    { 阴影 / 图案资源 }
    sh := ''; pt := '';
    for i:=0 to FExtraObjects.Count-1 do
    begin
      eo := TPDFExtraObject(FExtraObjects[i]);
      case eo.Kind of
        eoAxialShading, eoRadialShading:
          sh := sh+'/Sh'+IntToStr(i)+' '+IntToStr(eo.ObjNum)+' 0 R ';
        eoTilingPattern:
          pt := pt+'/P'+IntToStr(i)+' '+IntToStr(eo.ObjNum)+' 0 R ';
      end;
    end;
    if sh<>'' then s := s+' /Shading << '+sh+'>>';
    if pt<>'' then s := s+' /Pattern << '+pt+'>>';
    { 本页文本注释 }
    ann := '';
    for i:=0 to page.FAnnotObjNums.Count-1 do
    begin
      n := StrToIntDef(page.FAnnotObjNums[i],-1);
      if (n>=0) and (n<FExtraObjects.Count) then
        ann := ann+IntToStr(TPDFExtraObject(FExtraObjects[n]).ObjNum)+' 0 R ';
    end;
    if ann<>'' then ann := ' /Annots ['+ann+']';
    objs[page.FPageObjNum] := '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 '+
      FormatFloat('0.##',page.Width*MM_TO_PT)+' '+FormatFloat('0.##',page.Height*MM_TO_PT)+']'+
      ' /Resources << '+s+' >> /Contents '+IntToStr(page.FContentObjNum)+' 0 R '+ann+' >>';
  end;

  s := '<< /Type /Pages /Count '+IntToStr(PageCount)+' /Kids [';
  for pi:=0 to PageCount-1 do s := s+IntToStr(Pages[pi].FPageObjNum)+' 0 R ';
  objs[2] := s+'] >>';
  objs[1] := '<< /Type /Catalog /Pages 2 0 R >>';
  objs[3] := '<< /Title '+PDFDictStr(FTitle)+' /Author '+PDFDictStr(FAuthor)+
    ' /Subject '+PDFDictStr(FSubject)+' /Keywords '+PDFDictStr(FKeywords)+
    ' /Creator '+PDFDictStr(FCreator)+' >>';

  AStream.WriteBuffer(Header[1],Length(Header));
  for i:=1 to nobj do
  begin
    if Length(objs[i])=0 then Continue;
    offsets[i] := AStream.Position;
    s := IntToStr(i)+' 0 obj'#10+string(objs[i])+#10'endobj'#10;
    AStream.WriteBuffer(s[1],Length(s));
  end;
  xrefOff := AStream.Position;
  s := 'xref'#10'0 '+IntToStr(nobj+1)+#10+'0000000000 65535 f '#10;
  for i:=1 to nobj do s := s+Format('%.10d 00000 n '#10,[offsets[i]]);
  s := s+'trailer'#10'<< /Size '+IntToStr(nobj+1)+' /Root 1 0 R /Info 3 0 R >>'+
    #10'startxref'#10+IntToStr(xrefOff)+#10'%%EOF'#10;
  AStream.WriteBuffer(s[1],Length(s));
end;

procedure TPDFDocument.SaveToFile(const AFileName: string);
var FS: TFileStream;
begin
  FS := TFileStream.Create(AFileName,fmCreate);
  try SaveToStream(FS); finally FS.Free; end;
end;

end.
