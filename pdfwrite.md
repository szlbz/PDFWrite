# pdfwrite 使用说明

`src/pdfwrite.pas` 是纯 FPC 实现的 PDF 生成 API（输出 PDF 1.4，ISO 32000-1），
提供文档/页面/字体/图片/表格/图表/水印/二维码/条形码/图形状态等生成能力。
不依赖 LCL、DB 或第三方库，可用于控制台、服务端或任何 FPC 工程；
需要 DBGrid / DataSet 导出表格时使用配套单元 `pdfwriterdb.pas`（见文末）。

## 特性概览

* 页面：A0~A6、B0~B6、Letter、Legal 及自定义毫米尺寸，支持横向/纵向，多页文档
* 文本：标准 14 字体；TTF 嵌入为 Type0 / CIDFontType2 / Identity-H / FontFile2，
  附 ToUnicode CMap 与来自 hmtx 的 `/W` 宽度表（可复制、可搜索）；可选子集化
* 绘图：线段、矩形、圆角矩形、椭圆、圆、折线、多边形、状态式路径（M/L/C/h）、
  裁剪、`q/Q` 图形状态栈、虚线/线帽/线连接/斜接限制、矩阵拼接、原始内容流
* 图片：JPG / PNG / BMP 读取后解码为 8 位 RGB，FlateDecode 嵌入
* 二维码（fcl-image 生成）、条形码（Code128 / Code39 / EAN / 2of5 等码制，可选显示文字）
* 表格：表头行数/底色/标题行底色、自动折行与行高扩张、合并单元格、整表返回底边坐标
* 图表：柱状图 / 折线图 / 饼图
* 文字水印：旋转、整页平铺、不透明度（ExtGState `/ca`），始终绘制在正文最顶层
* 对象级资源：表单 XObject、轴向/径向渐变、平铺图案、文本注释

### 依赖

`pdfwrite.pas` 接口仅依赖 `SysUtils, Classes, Math, fpbarcode, pdfsubset`；
实现另外使用 FPC 自带的 `zlib` 与 `fcl-image`（`fpimage, fpcanvas, fpimgcanv,
fpreadpng, fpreadjpeg, fpreadbmp, fpwritepng, fpqrcodegen, fpimgqrcode, fpimgbarcode`）。
`pdfsubset.pas` 位于同目录，负责 TTF 子集化。

## 快速开始

```pascal
uses
  SysUtils, pdfwrite;

var
  D: TPDFDocument;
  P: TPDFWritePage;
begin
  D := TPDFDocument.Create(nil);
  try
    D.Title := '示例文档';
    P := D.AddPage(ptA4, poPortrait);

    { 中文必须使用可读的 TTF 字体文件：首次传入路径时自动 AddFont 并嵌入 }
    P.SetFont('C:\Windows\Fonts\simhei.ttf', 6);
    P.SetFillColor(20, 40, 90);
    P.WriteText(20, 30, 'PDF 生成 API 示例');

    P.SetStrokeColor(128, 0, 0);
    P.SetLineWidth(0.3);
    P.DrawLine(20, 35, 190, 35);

    P.SetFillColor(230, 235, 245);
    P.DrawRect(20, 45, 80, 30, True, True);

    D.SaveToFile('out.pdf');
  finally
    D.Free;
  end;
end;
```

纯英文/数字也可直接用预注册的标准字体，例如 `P.SetFont('Helvetica', 5)`。

## 构建与示例

`pdfwrite` 是普通单元，`uses pdfwrite` 并在工程搜索路径加入 `src` 即可。
命令行编译示例（PowerShell 或 cmd，在项目根目录 `pdfviewer\` 下执行）：

```bat
fpc -MObjFPC -Sh -Fusrc -FEtools tools\pdfwrite_demo.lpr
tools\pdfwrite_demo.exe
```

| 示例 | 说明 | 产物 |
| --- | --- | --- |
| `tools/pdfwrite_demo.lpr` | 全功能演示：水印（平铺/居中/0°）、线型与图形状态、对象级资源、StartDocument 复用 | `samples/pdfwrite_demo.pdf`、`samples/pdfwrite_demo_reuse.pdf` |
| `tools/pdfgen.lpr` | 简洁示例：文本/图形/表格/图表/二维码/条形码/横向页 | 由命令行参数指定输出路径 |
| `tools/pdfapi_demo.lpr` | 写入→读取→渲染→数据导出综合演示（含 `pdfwrite` 写作与 `pdfwriterdb` 导出） | `samples/api_write.pdf` 等 |
| `tools/pdfdbapi_demo.lpr` | DBGrid / DataSet 导出 PDF 表格（函数式与控件式） | `samples/pdfdbapi_*.pdf` |

## 坐标系与约定

1. **长度单位统一为毫米（mm）**，内部换算为 PDF 点（`1 mm = 72/25.4 pt`）。
   纸张与线宽、边距、字号、位置、间距都以 mm 计。
2. **原点在页面左上角，X 向右、Y 向下**。保存时页内容流开头自动插入
   `MM_TO_PT 0 0 -MM_TO_PT 0 Height*MM_TO_PT cm` 完成单位换算与 Y 翻转，
   文字基线在 `WriteText(X, Y)` 的 `(X, Y)` 处。
3. **字符串参数按 UTF-8 处理**（文本、类目名、条码/二维码内容、元数据）。
4. 绘图状态（颜色、线宽、字体、字号）在**当前页内**保持；每页初始状态为
   字体 `Helvetica`、字号 3.5 mm、线宽 0.2 mm、描边与填充均为黑色（0,0,0）。
5. `TPDFWritePage` 由 `TPDFDocument.AddPage` 创建，生命周期归文档所有，
   不要手动 `Free`。`StartDocument` 之后旧页面引用全部失效。

## TPDFDocument

| 成员 | 说明 |
| --- | --- |
| `Create(AOwner: TComponent)` | 创建文档，预注册 14 个标准字体（索引 0~13） |
| `AddPage` | 重载：无参（A4 纵向）、`(AWidthMM, AHeightMM)`、`(APaper, AOrientation)` |
| `Pages` / `PageCount` | `TPDFPages`（`Count` / `Items[i]`）与页数 |
| `Images` | `TPDFImages` 图片资源表 |
| `AddFont(AName, AFontFile = '', ASubset = True): Integer` | 注册/嵌入字体，返回字体索引 |
| `FontIndexOf(AName)` / `FontCount` | 按名称查索引 / 已注册字体数 |
| `AddFormXObject(AWidthMM, AHeightMM, AContent): Integer` | 添加表单 XObject，返回资源索引 |
| `AddAxialShading(X1, Y1, X2, Y2, AColor1, AColor2): Integer` | 轴向渐变 |
| `AddRadialShading(CX1, CY1, R1, CX2, CY2, R2, AColor1, AColor2): Integer` | 径向渐变 |
| `AddTilingPattern(AWidthMM, AHeightMM, XStepMM, YStepMM, AContent): Integer` | 平铺图案 |
| `ExtraObjectCount` | 额外对象数量（表单/渐变/图案/注释合计） |
| `StartDocument` | 清空页、图片、字体、额外对象并复位对象号，用于复用同一 `TPDFDocument` |
| `SaveToFile(AFileName)` / `SaveToStream(AStream)` | 写出 PDF（FlateDecode 压缩） |
| `Title` / `Author` / `Subject` / `Keywords` / `Creator` | 文档信息字典（/Info）；`Creator` 默认 `PDFWriter (pure FPC)` |

### 纸张尺寸

`AddPage(APaper, AOrientation)` 的尺寸由 `PDFPaperWidthMM` / `PDFPaperHeightMM`
提供，`poLandscape` 交换宽高：

| 枚举 | 尺寸 (mm) | 枚举 | 尺寸 (mm) | 枚举 | 尺寸 (mm) |
| --- | --- | --- | --- | --- | --- |
| `ptA0` | 841 × 1189 | `ptA5` | 148 × 210 | `ptB2` | 500 × 707 |
| `ptA1` | 594 × 841 | `ptA6` | 105 × 148 | `ptB3` | 353 × 500 |
| `ptA2` | 420 × 594 | `ptB0` | 1000 × 1414 | `ptB4` | 250 × 353 |
| `ptA3` | 297 × 420 | `ptB1` | 707 × 1000 | `ptB5` | 176 × 250 |
| `ptA4` | 210 × 297 | `ptB6` | 125 × 176 | `ptLetter` | 215.9 × 279.4 |
| | | | | `ptLegal` | 215.9 × 355.6 |

### 字体

文档创建时预注册 14 个标准 Type1 字体，索引固定为：

| 索引 | 名称 | 索引 | 名称 | 索引 | 名称 |
| --- | --- | --- | --- | --- | --- |
| 0 | `Helvetica` | 5 | `Courier-Bold` | 10 | `Times-Italic` |
| 1 | `Helvetica-Bold` | 6 | `Courier-Oblique` | 11 | `Times-BoldItalic` |
| 2 | `Helvetica-Oblique` | 7 | `Courier-BoldOblique` | 12 | `Symbol` |
| 3 | `Helvetica-BoldOblique` | 8 | `Times-Roman` | 13 | `ZapfDingbats` |
| 4 | `Courier` | 9 | `Times-Bold` | | |

* 标准字体不嵌入、不子集化，仅用 `/WinAnsiEncoding` 输出，**不能显示中文**：
  `WriteText` 对标准字体只会输出码点 < 256 的字符，其余替换为 `?`。
* 需要中文/Unicode 时必须提供 TTF 字体文件：

```pascal
{ 方式一：先注册再按名称或索引使用 }
D.AddFont('SimSun', 'C:\Windows\Fonts\simsun.ttc');   // AName 为族名，AFontFile 为文件路径
P.SetFont(D.FontIndexOf('SimSun'), 5);

{ 方式二：SetFont 传字体文件路径，首次自动 AddFont }
P.SetFont('C:\Windows\Fonts\simhei.ttf', 5, False, False);

{ 方式三：AddFont 的 AName 直接传文件路径 }
D.AddFont('C:\Windows\Fonts\simkai.ttf');
```

`AddFont` 行为：

* 若同名族已存在，直接返回已有索引，不重复注册；
* 文件存在 → 读入字体字节并嵌入：Type0 / CIDFontType2 / Identity-H /
  FontFile2（FlateDecode）+ ToUnicode CMap + `/W` 实际字宽（`/DW 1000`）；
  保存时按用到的码点做子集化（`ASubset = True`，默认），`ASubset = False` 则整字库嵌入；
* 文件不存在 → 退化为 Type1 标准字体（`IsStandard = True`），中文将显示为 `?`；
* BaseFont 名称由族名中的字母数字构成，超过 6 个字符时自动加 6 位子集前缀（`XXXXXX+名称`）。

### 图片资源（TPDFImages）

| 成员 | 说明 |
| --- | --- |
| `AddFromFile(AFileName): Integer` | 读取 `.jpg` / `.bmp` / `.png` 文件，返回图片索引；文件不存在抛 `EPDFWriterError` |
| `AddFromPngBytes(AData: RawByteString): Integer` | 从 PNG 字节流添加图片 |
| `Count` / `Items[i]`（默认属性） | 数量与 `TPDFImageItem`（`WidthPx`、`HeightPx`、`ColorSpace`、`Bits`、`Filter` 等） |

所有图片统一解码为 8 位 RGB（`DeviceRGB`）并以 FlateDecode 流嵌入，
不支持透明通道与 DCT 直通。

## TPDFWritePage

由 `TPDFDocument.AddPage` 返回，属性 `Width` / `Height`（mm）与 `Document`。

### 绘图状态

| 方法 | 说明 |
| --- | --- |
| `SetFont(AFontIndex: Integer; ASize: Double; ABold: Boolean = False; AItalic: Boolean = False)` | 按字体索引设置字体与字号（mm），索引越界抛异常 |
| `SetFont(AFamilyName: string; ASize: Double; ABold: Boolean = False; AItalic: Boolean = False)` | 按族名/字体文件路径设置，未注册时自动 `AddFont` |
| `SetFillColor(R, G, B: Byte)` / `SetFillColor(TPDFRGB)` | 填充色 |
| `SetStrokeColor(R, G, B: Byte)` / `SetStrokeColor(TPDFRGB)` | 描边色 |
| `SetLineWidth(AWidthMM: Double)` | 线宽（mm），负值按 0 处理 |

> `ABold` / `AItalic` 只记录页状态，不改变字体资源：嵌入 TTF 不做合成粗斜体。
> 目前唯一使用该标记的是 `DrawTable` 的 `HeaderBold`（以 0.18 mm 偏移重绘两次模拟粗体）。
> 需要真正的粗体/斜体时，请加载对应的粗体/斜体字体文件。

### 文本

| 方法 | 说明 |
| --- | --- |
| `WriteText(X, Y: Double; const AText: string)` | 以 `(X, Y)` 为基线起点、当前字体与填充色写一行 UTF-8 文本 |
| `TextWidth(const AText: string): Double` | 返回文本宽度（mm） |

`TextWidth` 估算规则：标准字体按内置 Helvetica/Times/Courier 宽度表计算
（仅 ASCII 32~126）；嵌入字体按“码点数 × 字号”估算（不读实际字形宽度，
右对齐排版时请预留余量）。

### 基本图元

| 方法 | 说明 |
| --- | --- |
| `DrawLine(X1, Y1, X2, Y2)` | 直线（描边色、线宽） |
| `DrawRect(X, Y, W, H; AFill = False; AStroke = True)` | 矩形 |
| `DrawRoundedRect(X, Y, W, H, ARadius; AFill = False; AStroke = True)` | 圆角矩形（贝塞尔近似） |
| `DrawEllipse(X, Y, W, H; AFill = False; AStroke = True)` | 椭圆（外接矩形） |
| `DrawCircle(CX, CY, R; AFill = False; AStroke = True)` | 圆 |
| `DrawPolyline(const APoints: array of TPDFPoint)` | 折线（至少 2 点） |
| `DrawPolygon(const APoints: array of TPDFPoint; AFill = True; AStroke = True)` | 闭合多边形（至少 3 点） |
| `DrawPath(const APathData: string; AFill = False; AStroke = True)` | 路径数据字符串（实验性，复杂路径请用状态式路径） |

### 状态式路径

```pascal
P.ResetPath;
P.MoveTo(20, 100);
P.LineTo(60, 80);
P.CubicCurveTo(80, 70, 100, 90, 120, 100);   // 两控制点 + 终点
P.ClosePath;
P.SetFillColor(200, 220, 255);
P.SetStrokeColor(60, 90, 160);
P.FillStrokePath;                             // 组合路径后立即输出并复位
```

| 方法 | 说明 |
| --- | --- |
| `ResetPath` | 清空当前路径 |
| `MoveTo(X, Y)` / `MoveTo(TPDFPoint)` | 起点 |
| `LineTo(X, Y)` / `LineTo(TPDFPoint)` | 直线段 |
| `CubicCurveTo(X1, Y1, X2, Y2, XTo, YTo)` / `(TPDFPoint 三参数)` | 三次贝塞尔 |
| `CubicCurveToV(X2, Y2, XTo, YTo)` | 第一控制点取当前点 |
| `CubicCurveToY(X1, Y1, XTo, YTo)` | 第二控制点与终点相同 |
| `ClosePath` | 闭合子路径（`h`，不输出） |
| `ClosePathStroke` / `StrokePath` / `FillPath` / `FillEvenOddPath` / `FillStrokePath` / `FillEvenOddStrokePath` | 结束并输出路径（描边/填充/奇偶填充/填充描边） |

### 图片、二维码、条形码

| 方法 | 说明 |
| --- | --- |
| `DrawImage(X, Y, W, H; AImageIndex: Integer)` | 在 `(X, Y)` 以 `W × H`（mm）绘制已登记图片；索引越界抛异常 |
| `DrawImage(X, Y, W, H; const AFileName: string)` | 先 `Images.AddFromFile` 再绘制 |
| `DrawQRCode(X, Y, Size: Double; const AText: string)` | 二维码，左上角 `(X, Y)`，边长 `Size` mm；纠错等级 M、4 模块静区、自动掩码 |
| `DrawQRCode(X, Y, Size: Double; ANumber: Int64)` | 以整数字符串生成二维码 |
| `DrawBarcode(X, Y, W, H, AText; AEncoding = be128B; AShowText = False): Double` | 条码，返回实际占用高度（mm） |
| `DrawBarcode(X, Y, W, H, ANumber: Int64; …)` | 以整数生成条码 |

* `DrawQRCode`：`Size <= 0`、内容为空/过长/无法编码时抛 `EPDFWriterError`。
* `DrawBarcode`：`W` / `H` 必须大于 0，内容无法按所选码制编码时抛异常；
  `AShowText = True` 时在条码下方居中绘制文字（使用当前字体/字号/填充色），
  返回值 = `H + (字号 + 1)`，否则等于 `H`。
* `AEncoding` 为 fcl-image `fpbarcode.TBarcodeEncoding`：
  `be128A`、`be128B`（默认）、`be128C`、`be2of5industrial`、`be2of5interleaved`、
  `be2of5matrix`、`be39`、`be39Extended`、`be93`、`be93Extended`、`beCodabar`、
  `beEAN13`、`beEAN8`、`beMSI`、`bePostNet`。

### 表格 DrawTable

```pascal
function DrawTable(X, Y: Double; AColCount: Integer;
  const AColWidths, ARowHeights: array of Double;
  const ACells: array of string;
  const AStyle: TPDFTableStyle): Double; overload;

function DrawTable(X, Y: Double; AColCount: Integer;
  const AColWidths, ARowHeights: array of Double;
  const ACells: array of string;
  const AStyle: TPDFTableStyle;
  const AMerges: array of TPDFMerge): Double; overload;
```

* `AColWidths` 长度必须等于 `AColCount`；`ARowHeights` 为每行行高下限（mm）；
  `ACells` 按行优先排列，数量必须为 `列数 × 行数`；
  以上任一不满足、列宽/行高 `<= 0`、`HeaderRows < 0` 或 `LineWidth <= 0`
  均抛 `EPDFWriterError`。返回表格**底边 Y 坐标**（mm），便于续接下一块内容。
* 单元格文字沿用进入时的字体（当前字体）与字号。
* 折行：`WrapToWidth` 先按显式换行（CR/LF）分段，再按 UTF-8 字符边界切分；
  行高不足时自动增高；跨行合并所需高度会分摊到覆盖的各行。
* 表头：前 `HeaderRows` 行整行填充 `HeaderFill`（且延伸到从表头起始的合并区）；
  若 `HeaderTitleFill` 与 `HeaderFill` 不同，首行（以及从首行起始的跨行合并区）
  再填 `HeaderTitleFill`；前 `HeaderRows` 行文字使用 `HeaderAlign` 与
  `HeaderBold` 粗体模拟。
* 合并：`PDFMerge(ACol1, ARow1, ACol2, ARow2)`（0 基，含边界），越界/顺序错误/
  相互重叠抛异常；合并区内网格线自动省略；文字取主格（左上角格）的
  `ACells[Row1*AColCount + Col1]`，在合并区域内垂直居中、按对齐方式水平排布，
  被覆盖格的文字被忽略。
* 文字颜色：`TextColor` 非全黑时覆盖文字色，否则沿用进入 `DrawTable` 时的填充色。
* 表格样式 `TPDFTableStyle` 字段：

| 字段 | 默认值（`PDFDefaultTableStyle`） | 说明 |
| --- | --- | --- |
| `DrawBorder` / `DrawGrid` | `True` / `True` | 外框线 / 内网格线 |
| `LineWidth` | `0.25` | 线宽（mm），须 > 0 |
| `LineColor` | `(150,150,150)` | 线色 |
| `TextColor` | `(0,0,0)` | 单元格文字色；全黑表示沿用当前填充色 |
| `HeaderFill` | `(230,235,245)` | 表头行底色 |
| `HeaderTitleFill` | 同 `HeaderFill` | 首行（标题行）底色 |
| `FillHeader` | `True` | 是否填充表头底色 |
| `HeaderRows` | `1` | 表头行数 |
| `HeaderBold` | `True` | 表头是否粗体模拟 |
| `Padding` | `1.5` | 单元格内边距（mm） |
| `Align` | `taLeft` | 正文对齐：`taLeft` / `taCenter` / `taRight` |
| `HeaderAlign` | `taCenter` | 表头对齐 |

### 图表 DrawChart

```pascal
function DrawChart(X, Y, W, H: Double; AKind: TPDFChartKind;
  const ACategories: array of string; const AValues: array of Double;
  const AStyle: TPDFChartStyle): Double;
```

* `X, Y, W, H` 为图表区域（mm）；返回 `Y + H`。
* `AKind`：`ckBar`（柱状）、`ckLine`（折线）、`ckPie`（饼图）。
* 柱/折线：纵轴基准 0，最高刻度取 `AValues` 最大值；`ShowGrid` 为真时绘制
  5 条水平网格线及刻度值；每项下方居中绘制 `ACategories[i]`；`BarGapRatio`
  控制柱间间隙比例（默认 0.3）。
* 饼图：按 `Max(0, AValues[i])` 占比顺序画扇形，无坐标轴与类别标签。
* 系列颜色由 `BarColor` 按 `(R + i*47, G + i*83, B + i*131) mod 256` 逐项派生。
* 标题在顶部居中绘制，字号为 `LabelSize * 1.4`。
* 当前版本仅使用下列字段：`ChartTitle`、`ShowGrid`、`BarColor`、`GridColor`、
  `TextColor`、`LineWidth`、`LabelSize`、`BarGapRatio`；
  `SeriesName`、`ShowLegend`、`ShowValueLabels`、`AxisColor` 为预留字段，尚未绘制。
* 图表样式 `TPDFChartStyle` 默认值（`PDFDefaultChartStyle`）：
  `ChartTitle=''`、`SeriesName=''`、`ShowLegend=True`、`ShowGrid=True`、
  `ShowValueLabels=False`、`BarColor=(60,120,200)`、`GridColor=(220,220,220)`、
  `AxisColor=(100,100,100)`、`TextColor=(40,40,40)`、`LineWidth=0.3`、
  `LabelSize=0`（0 表示沿用当前字号）、`BarGapRatio=0.3`。

### 文字水印 DrawWatermark

```pascal
procedure DrawWatermark(const AText: string;
  const AStyle: TPDFWatermarkStyle); overload;
procedure DrawWatermark(const AText: string); overload;   // 使用默认样式
```

* 水印使用当前字体（默认为 `Helvetica`），字号取 `AStyle.FontSize`（mm）；
  `FontSize <= 0` 抛异常，`Opacity <= 0` 直接不绘制。
* 水印内容写入**顶层内容流**，保存时始终追加在正文之后（最顶层），
  因此在正文之前或之后调用效果相同，也不会被正文遮挡。
* 不透明度通过每页独立的 ExtGState（`/ca`、`/CA`）实现，
  相同不透明度复用同一 ExtGState。
* `Tile = True` 时按 `SpacingX` / `SpacingY` 平铺整页，为 0 时自动取
  “旋转后文字包围盒尺寸 + 20 mm”；`Tile = False` 时在页面中心绘制单个水印。
* `Angle` 为角度制，默认 `-30`（向右上倾斜）；`Angle = 0` 为水平。
* 水印样式 `TPDFWatermarkStyle` 默认值（`PDFDefaultWatermarkStyle`）：

| 字段 | 默认值 | 说明 |
| --- | --- | --- |
| `FontSize` | `20` | 字号（mm） |
| `Color` | `(160,160,160)` | 颜色 |
| `Opacity` | `0.20` | 不透明度（0~1） |
| `Angle` | `-30` | 旋转角度（度） |
| `Tile` | `True` | 整页平铺 / 页面居中单个 |
| `SpacingX` / `SpacingY` | `0` / `0` | 平铺间距（mm），0 自动 |

### 线型、图形状态与原始内容

| 方法 | 说明 |
| --- | --- |
| `SetDashPattern(const APattern: array of Double; APhase: Double)` | 虚线，元素为 mm；空数组恢复实线 |
| `SetLineCapStyle(AStyle: TPDFLineCapStyle)` | `lcButt` / `lcRound` / `lcSquare` |
| `SetLineJoinStyle(AStyle: TPDFLineJoinStyle)` | `ljMiter` / `ljRound` / `ljBevel` |
| `SetMiterLimit(AMiterLimit: Double)` | 斜接限制（小于 1 按 1 处理） |
| `ClipPath` / `ClipPathEvenOdd` | 用当前状态式路径设置裁剪区（`W n` / `W* n`）并清空路径 |
| `PushGraphicsStack` / `PopGraphicsStack` | `q` / `Q` 保存与恢复图形状态 |
| `ConcatMatrix(A, B, C, D, E, F: Double)` | `cm` 拼接变换矩阵（mm 坐标空间） |
| `WriteRawContent(const AContent: string)` | 直接追加原始 PDF 内容流算子（处于 mm、左上原点、Y 向下的已变换空间） |

### 对象级资源绘制

先由文档登记资源，再由页面引用：

```pascal
{ 表单 XObject }
idx := D.AddFormXObject(80, 30, '0 0 1 RG 2 w 5 5 70 20 re S');  // 内容用 mm 坐标
P.DrawForm(idx);                       // 原位 / 当前用户空间绘制
P.DrawForm(idx, 20, 200, 80, 30);      // 缩放到 (X, Y, W, H)（mm）

{ 轴向渐变与径向渐变：坐标按 PDF 点（pt，左下原点）给出 }
sh := D.AddAxialShading(0, 0, 200, 0, PDFColor(255, 0, 0), PDFColor(0, 0, 255));
P.PushGraphicsStack;
P.PaintShading(sh);                    // 之后用 ClipPath 限定区域再 PaintShading
P.PopGraphicsStack;

{ 平铺图案：内容用 mm 坐标 }
pt := D.AddTilingPattern(10, 10, 10, 10, '0.8 0.8 0.8 RG 1 w 0 5 m 10 5 l S');
if P.SetPatternFill(pt) then
  P.DrawRect(20, 20, 80, 40, True, False);   // 以图案填充

{ 文本注释（PDF 注释，非页面内容），返回对象索引，坐标 mm }
P.AddTextAnnotation(20, 20, 6, 6, '批注内容');
```

| 方法 | 说明 |
| --- | --- |
| `DrawForm(AIndex)` | 在当前用户空间执行表单 XObject `/Fm<i> Do` |
| `DrawForm(AIndex, X, Y, W, H)` | 按表单登记尺寸缩放到 `W × H` 并平移到 `(X, Y)`，索引越界或资源类型不符抛异常 |
| `PaintShading(AIndex)` | `/Sh<i> sh` 填充当前裁剪区；索引越界抛异常 |
| `SetPatternFill(AIndex): Boolean` | 设置图案填充色 `/Pattern cs /P<i> scn`，索引无效返回 `False` |
| `AddTextAnnotation(X, Y, W, H, AContents): Integer` | 在 `(X, Y, W, H)`（mm）添加文本注释，返回额外对象索引 |

> 渐变（`AddAxialShading` / `AddRadialShading`）的坐标未做 mm 换算，
> 按 `1 mm ≈ 2.8346 pt` 自行换算，且原点为左下角。
> 表单与平铺图案的 `AContent` 使用与页面一致的 mm 坐标（自动附加单位换算与 Y 翻转）。

## 全局函数

| 函数 | 说明 |
| --- | --- |
| `PDFColor(R, G, B): TPDFRGB` | 构造颜色记录 |
| `PDFPoint(X, Y): TPDFPoint` | 构造点记录 |
| `PDFMerge(ACol1, ARow1, ACol2, ARow2): TPDFMerge` | 构造合并区域 |
| `PDFPaperWidthMM(APaper)` / `PDFPaperHeightMM(APaper)` | 纸张宽 / 高（mm） |
| `PDFDefaultTableStyle` / `PDFDefaultChartStyle` / `PDFDefaultWatermarkStyle` | 取默认样式后按需修改 |

常量：`PDF_A4_WIDTH = 210.0`、`PDF_A4_HEIGHT = 297.0`（mm）。

## 异常

所有输入参数错误统一抛出 `EPDFWriterError = class(Exception)`，常见触发点：

* 图片文件不存在、图片索引越界（`DrawImage`）
* 字体索引越界，或 `DrawWatermark` 字号无效
* 二维码：边长 `<= 0`、内容为空、内容过长或无法编码、PNG 生成失败
* 条形码：宽高 `<= 0`、内容为空、内容无法用所选码制编码
* 表格：列数 `<= 0`、列宽数组长度不符、无行、单元格数量不符、列宽/行高 `<= 0`、
  线宽 `<= 0`、`HeaderRows < 0`、合并区越界/顺序错误、合并区重叠
* 表单/阴影索引越界、资源类型不是表单

## 输出与兼容性

* 文件头 `%PDF-1.4`，经典交叉引用表 + `trailer`（`/Root`、`/Info`）。
* 页面内容流、字体文件、ToUnicode CMap、图片均以 FlateDecode 压缩。
* 嵌入字体为标准 PDF 结构（Type0 + CIDFontType2 + Identity-H + FontFile2 +
  ToUnicode + `/W`），支持文本搜索与复制。
* 与 `ofdwriter` 的调用风格、表格默认样式及参数校验保持一致；
  线型、图形状态、表单/阴影/图案/注释等对象级能力对齐 fcl-pdf 的 `TPDFPage`。

## 相关文件

| 文件 | 说明 |
| --- | --- |
| `src/pdfwrite.pas` | 本单元（纯 FPC） |
| `src/pdfsubset.pas` | TTF 子集化（`SubsetTrueTypeFont`），被 `pdfwrite` 调用 |
| `src/pdfwriterdb.pas` | DBGrid / DataSet 导出 PDF 表格（依赖 `DB`、`DBGrids`）：`PDFExportDBGrid`、`PDFExportDataSet`、`TPDFDBExporter` 控件（带 IDE 图标） |
| `tools/pdfwrite_demo.lpr` | 全功能控制台示例 |
| `tools/pdfgen.lpr` | 简洁示例（`paramstr(1)` 指定输出文件） |
| `samples/pdfwrite_demo.pdf` | `pdfwrite_demo` 的生成结果 |
| `samples/pdfwrite_demo_reuse.pdf` | `StartDocument` 复用演示结果 |
