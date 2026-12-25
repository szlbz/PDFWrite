unit pdfsubset;

{ =====================================================================

Local modifications by Qiufeng(QQ: 315795176),
2026-12-23. Upstream original copyright stays with its respective authors.    

  字体子集化（供 pdfwrite 嵌入字体时使用）

  从 TrueType 轮廓字体（TTF）中只保留指定 Unicode 码点对应的字形，
  重建 head / hhea / maxp / hmtx / cmap / loca / glyf / name / post / OS/2
  等表，输出可独立加载的 TrueType 字体字节。

  相比 ofdsubset，本单元额外输出"Unicode 码点 -> 子集内 GID"映射
  （TCPGIDPair 数组），供 PDF 的 CIDFontType2 / Identity-H 编码直接使用。

  不支持的情况（CFF 轮廓的 OTF、缺少 glyf/loca、格式异常等）返回
  原始字体数据，映射数组为空，由调用方按整字体嵌入。
  ===================================================================== }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes;

type
  TLongWordArray = array of LongWord;
  TWordArray = array of Word;
  TCPGIDPair = record
    CodePoint: LongWord;
    GID: Word;
  end;
  TCPGIDPairs = array of TCPGIDPair;

{ 判断字体内是否含 TrueType 轮廓表（glyf / loca） }
function IsTrueTypeOutline(const AData: RawByteString): Boolean;

{ 返回子集化后的 TrueType 字体数据；ACodePoints 为文档实际用到的码点。
  AMap 返回子集内每个码点对应的 GID（用于 PDF Identity-H）。
  不支持子集化或解析失败时返回 AData 原样、AMap 为空，不抛异常。 }
function SubsetTrueTypeFont(const AData: RawByteString;
  const ACodePoints: array of LongWord; out AMap: TCPGIDPairs): RawByteString;

implementation

type
  ESubsetError = class(Exception);

  TTableRec = record
    Tag: LongWord;
    Checksum: LongWord;
    Offset: LongWord;
    Length: LongWord;
  end;
  TTableRecs = array of TTableRec;

  TCmapLookup = record
    Base: Integer;       // 选中子表在 cmap 表数据内的偏移
    Format: Integer;     // 4 或 12
  end;

  TCompRef = record
    RelPos: Integer;     // 组件 glyphIndex 相对字形起点的偏移
    Gid: Word;
  end;
  TCompRefs = array of TCompRef;

  TByteBuf = record
    Data: RawByteString;
    Len: Integer;
    Cap: Integer;
  end;

  TOutTable = record
    Tag: LongWord;
    Data: RawByteString;
  end;
  TOutTables = array of TOutTable;

{ ---------------------------------------------------------------------
  基础工具
  --------------------------------------------------------------------- }

function MkTag(const S: string): LongWord; inline;
begin
  Result := (LongWord(Ord(S[1])) shl 24) or (LongWord(Ord(S[2])) shl 16) or
            (LongWord(Ord(S[3])) shl 8) or LongWord(Ord(S[4]));
end;

procedure CheckRange(const D: RawByteString; AOff, ASize: Integer);
begin
  if (AOff < 0) or (ASize < 0) or (Int64(AOff) + Int64(ASize) > Int64(Length(D))) then
    raise ESubsetError.Create('字体数据越界');
end;

function BE16(const D: RawByteString; AOff: Integer): Word;
begin
  CheckRange(D, AOff, 2);
  Result := (Word(Ord(D[AOff + 1])) shl 8) or Word(Ord(D[AOff + 2]));
end;

function BE32(const D: RawByteString; AOff: Integer): LongWord;
begin
  CheckRange(D, AOff, 4);
  Result := (LongWord(Ord(D[AOff + 1])) shl 24) or
            (LongWord(Ord(D[AOff + 2])) shl 16) or
            (LongWord(Ord(D[AOff + 3])) shl 8) or
            LongWord(Ord(D[AOff + 4]));
end;

procedure StrSetBE16(var S: RawByteString; AOff: Integer; V: Word); inline;
begin
  S[AOff + 1] := AnsiChar(Byte(V shr 8));
  S[AOff + 2] := AnsiChar(Byte(V and $FF));
end;

procedure StrSetBE32(var S: RawByteString; AOff: Integer; V: LongWord); inline;
begin
  S[AOff + 1] := AnsiChar(Byte(V shr 24));
  S[AOff + 2] := AnsiChar(Byte((V shr 16) and $FF));
  S[AOff + 3] := AnsiChar(Byte((V shr 8) and $FF));
  S[AOff + 4] := AnsiChar(Byte(V and $FF));
end;

procedure BufInit(var B: TByteBuf); inline;
begin
  SetLength(B.Data, 0);
  B.Len := 0;
  B.Cap := 0;
end;

procedure BufGrow(var B: TByteBuf; AExtra: Integer);
var
  NewCap: Integer;
begin
  if B.Len + AExtra <= B.Cap then
    Exit;
  NewCap := B.Cap;
  if NewCap < 256 then
    NewCap := 256;
  while NewCap < B.Len + AExtra do
    NewCap := NewCap * 2;
  SetLength(B.Data, NewCap);
  B.Cap := NewCap;
end;

procedure BufAddByte(var B: TByteBuf; V: Byte); inline;
begin
  BufGrow(B, 1);
  Inc(B.Len);
  B.Data[B.Len] := AnsiChar(V);
end;

procedure BufAddBytes(var B: TByteBuf; const AData: RawByteString;
  AStart, ACount: Integer);
begin
  if ACount <= 0 then
    Exit;
  BufGrow(B, ACount);
  Move(AData[AStart + 1], B.Data[B.Len + 1], ACount);
  Inc(B.Len, ACount);
end;

procedure BufAddZeros(var B: TByteBuf; ACount: Integer);
var
  i: Integer;
begin
  if ACount <= 0 then
    Exit;
  BufGrow(B, ACount);
  for i := 1 to ACount do
    B.Data[B.Len + i] := #0;
  Inc(B.Len, ACount);
end;

procedure BufAddBE16(var B: TByteBuf; V: Word); inline;
begin
  BufAddByte(B, Byte(V shr 8));
  BufAddByte(B, Byte(V and $FF));
end;

procedure BufAddBE32(var B: TByteBuf; V: LongWord); inline;
begin
  BufAddByte(B, Byte(V shr 24));
  BufAddByte(B, Byte((V shr 16) and $FF));
  BufAddByte(B, Byte((V shr 8) and $FF));
  BufAddByte(B, Byte(V and $FF));
end;

procedure BufSetBE16(var B: TByteBuf; AOff: Integer; V: Word); inline;
begin
  B.Data[AOff + 1] := AnsiChar(Byte(V shr 8));
  B.Data[AOff + 2] := AnsiChar(Byte(V and $FF));
end;

function BufToStr(const B: TByteBuf): RawByteString;
begin
  SetLength(Result, B.Len);
  if B.Len > 0 then
    Move(B.Data[1], Result[1], B.Len);
end;

function ChecksumOf(const D: RawByteString; AStart, ALen: Integer): LongWord;
var
  p, Rem: Integer;
  Sum, W: LongWord;
begin
  Sum := 0;
  p := AStart;
  Rem := ALen;
  while Rem >= 4 do
  begin
    W := (LongWord(Ord(D[p + 1])) shl 24) or
         (LongWord(Ord(D[p + 2])) shl 16) or
         (LongWord(Ord(D[p + 3])) shl 8) or
         LongWord(Ord(D[p + 4]));
    Inc(Sum, W);
    Inc(p, 4);
    Dec(Rem, 4);
  end;
  if Rem > 0 then
  begin
    W := 0;
    if Rem >= 1 then W := W or (LongWord(Ord(D[p + 1])) shl 24);
    if Rem >= 2 then W := W or (LongWord(Ord(D[p + 2])) shl 16);
    if Rem >= 3 then W := W or (LongWord(Ord(D[p + 3])) shl 8);
    Inc(Sum, W);
  end;
  Result := Sum;
end;

{ ---------------------------------------------------------------------
  sfnt 目录解析
  --------------------------------------------------------------------- }

function ParseDirectory(const AData: RawByteString; AFaceIndex: Integer): TTableRecs;
var
  FaceOff, Off, Len: LongWord;
  NumTables, i: Integer;
  RecOff: Integer;
begin
  Result := nil;
  if Length(AData) < 12 then
    raise ESubsetError.Create('字体数据过短');
  if BE32(AData, 0) = MkTag('ttcf') then
  begin
    if BE32(AData, 8) = 0 then
      raise ESubsetError.Create('TTC 无字体面');
    if (AFaceIndex < 0) or (LongWord(AFaceIndex) >= BE32(AData, 8)) then
      raise ESubsetError.Create('TTC 字体序号越界');
    FaceOff := BE32(AData, 12 + AFaceIndex * 4);
  end
  else
    FaceOff := 0;
  CheckRange(AData, Integer(FaceOff), 12);
  NumTables := BE16(AData, Integer(FaceOff) + 4);
  if NumTables = 0 then
    raise ESubsetError.Create('字体没有表');
  CheckRange(AData, Integer(FaceOff) + 12, NumTables * 16);
  SetLength(Result, NumTables);
  for i := 0 to NumTables - 1 do
  begin
    RecOff := Integer(FaceOff) + 12 + i * 16;
    Result[i].Tag := BE32(AData, RecOff);
    Result[i].Checksum := BE32(AData, RecOff + 4);
    Result[i].Offset := BE32(AData, RecOff + 8);
    Result[i].Length := BE32(AData, RecOff + 12);
    Off := Result[i].Offset;
    Len := Result[i].Length;
    if (Off > LongWord(Length(AData))) or (Len > LongWord(Length(AData))) then
      raise ESubsetError.Create('字体表越界');
    CheckRange(AData, Integer(Off), Integer(Len));
  end;
end;

function FindTable(const T: TTableRecs; ATag: LongWord): Integer;
var
  i: Integer;
begin
  for i := 0 to High(T) do
    if T[i].Tag = ATag then
      Exit(i);
  Result := -1;
end;

function GetTableData(const AData: RawByteString; const T: TTableRecs;
  AIndex: Integer): RawByteString;
begin
  if AIndex < 0 then
    Exit('');
  Result := Copy(AData, T[AIndex].Offset + 1, T[AIndex].Length);
end;

{ ---------------------------------------------------------------------
  cmap 查询
  --------------------------------------------------------------------- }

function ChooseCmap(const ACmap: RawByteString): TCmapLookup;
var
  NumTables, i, RecOff, BestScore, Score, Fmt: Integer;
  Plat, Enc: Word;
  Off: LongWord;
begin
  Result.Base := -1;
  Result.Format := 0;
  BestScore := 0;
  CheckRange(ACmap, 0, 4);
  NumTables := BE16(ACmap, 2);
  CheckRange(ACmap, 4, NumTables * 8);
  for i := 0 to NumTables - 1 do
  begin
    RecOff := 4 + i * 8;
    Plat := BE16(ACmap, RecOff);
    Enc := BE16(ACmap, RecOff + 2);
    Off := BE32(ACmap, RecOff + 4);
    if Off > LongWord(Length(ACmap)) then
      Continue;
    CheckRange(ACmap, Integer(Off), 4);
    Fmt := BE16(ACmap, Integer(Off));
    Score := 0;
    if Fmt = 12 then
    begin
      if (Plat = 3) and (Enc = 10) then Score := 6
      else if Plat = 0 then Score := 5
      else if Plat = 3 then Score := 4;
    end
    else if Fmt = 4 then
    begin
      if (Plat = 3) and (Enc = 1) then Score := 3
      else if Plat = 0 then Score := 2
      else if (Plat = 3) and (Enc = 0) then Score := 1;
    end;
    if Score > BestScore then
    begin
      BestScore := Score;
      Result.Base := Integer(Off);
      Result.Format := Fmt;
    end;
  end;
  if Result.Base < 0 then
    raise ESubsetError.Create('字体缺少可用的 Unicode cmap 子表');
end;

function CmapGlyph(const ACmap: RawByteString; const L: TCmapLookup;
  ACode: LongWord): LongWord;
var
  SegCount, Lo, Hi, Mid, Seg: Integer;
  EndPos, StartPos, DeltaPos, RangePos, p: Integer;
  EndCode, StartCode, IdDelta, IdRangeOffset, WordVal: Word;
begin
  Result := 0;
  if L.Format = 12 then
  begin
    if ACode > $10FFFF then
      Exit;
    CheckRange(ACmap, L.Base, 16);
    SegCount := Integer(BE32(ACmap, L.Base + 12));
    CheckRange(ACmap, L.Base + 16, SegCount * 12);
    Lo := 0;
    Hi := SegCount - 1;
    while Lo <= Hi do
    begin
      Mid := (Lo + Hi) shr 1;
      p := L.Base + 16 + Mid * 12;
      if ACode < BE32(ACmap, p) then
        Hi := Mid - 1
      else if ACode > BE32(ACmap, p + 4) then
        Lo := Mid + 1
      else
      begin
        Result := BE32(ACmap, p + 8) + (ACode - BE32(ACmap, p));
        Exit;
      end;
    end;
  end
  else if L.Format = 4 then
  begin
    if ACode > $FFFF then
      Exit;
    CheckRange(ACmap, L.Base, 14);
    SegCount := BE16(ACmap, L.Base + 6) div 2;
    EndPos := L.Base + 14;
    StartPos := EndPos + 2 * SegCount + 2;
    DeltaPos := StartPos + 2 * SegCount;
    RangePos := DeltaPos + 2 * SegCount;
    CheckRange(ACmap, EndPos, 8 * SegCount + 2);
    Seg := -1;
    Lo := 0;
    Hi := SegCount - 1;
    while Lo <= Hi do
    begin
      Mid := (Lo + Hi) shr 1;
      if ACode <= BE16(ACmap, EndPos + Mid * 2) then
      begin
        Seg := Mid;
        Hi := Mid - 1;
      end
      else
        Lo := Mid + 1;
    end;
    if Seg < 0 then
      Exit;
    EndCode := BE16(ACmap, EndPos + Seg * 2);
    StartCode := BE16(ACmap, StartPos + Seg * 2);
    if (ACode < StartCode) or (ACode > EndCode) then
      Exit;
    IdDelta := BE16(ACmap, DeltaPos + Seg * 2);
    IdRangeOffset := BE16(ACmap, RangePos + Seg * 2);
    if IdRangeOffset = 0 then
      Result := (ACode + IdDelta) and $FFFF
    else
    begin
      p := RangePos + Seg * 2 + IdRangeOffset + 2 * Integer(ACode - StartCode);
      WordVal := BE16(ACmap, p);
      if WordVal <> 0 then
        Result := (WordVal + IdDelta) and $FFFF
      else
        Result := 0;
    end;
  end;
  { 其他格式不提供映射 }
end;

{ ---------------------------------------------------------------------
  glyf / loca
  --------------------------------------------------------------------- }

function LocaOffset(const ALoca: RawByteString; AIndex: Integer;
  ALongFormat: Boolean): LongWord;
begin
  if ALongFormat then
    Result := BE32(ALoca, AIndex * 4)
  else
    Result := LongWord(BE16(ALoca, AIndex * 2)) * 2;
end;

{ 解析复合字形组件，返回各组件 glyphIndex 相对字形起点的偏移（AStart 为 0 基） }
function ParseCompositeGlyf(const AGlyf: RawByteString; AStart, AEnd: Integer): TCompRefs;
var
  p, Flags: Integer;
  Gid: Word;
begin
  Result := nil;
  p := AStart + 10;
  repeat
    if p + 4 > AEnd then
      raise ESubsetError.Create('复合字形数据不完整');
    Flags := BE16(AGlyf, p);
    Gid := BE16(AGlyf, p + 2);
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)].RelPos := p + 2 - AStart;
    Result[High(Result)].Gid := Gid;
    Inc(p, 4);
    if (Flags and $0001) <> 0 then
      Inc(p, 4)
    else
      Inc(p, 2);
    if (Flags and $0008) <> 0 then
      Inc(p, 2)
    else if (Flags and $0040) <> 0 then
      Inc(p, 4)
    else if (Flags and $0080) <> 0 then
      Inc(p, 8);
    if p > AEnd then
      raise ESubsetError.Create('复合字形数据越界');
  until (Flags and $0020) = 0;
end;

{ ---------------------------------------------------------------------
  排序与映射
  --------------------------------------------------------------------- }

procedure SortLongWords(var A: TLongWordArray);
  procedure QSort(L, R: Integer);
  var
    i, j: Integer;
    Pivot, T: LongWord;
  begin
    i := L;
    j := R;
    Pivot := A[(L + R) shr 1];
    repeat
      while A[i] < Pivot do Inc(i);
      while A[j] > Pivot do Dec(j);
      if i <= j then
      begin
        T := A[i];
        A[i] := A[j];
        A[j] := T;
        Inc(i);
        Dec(j);
      end;
    until i > j;
    if L < j then QSort(L, j);
    if i < R then QSort(i, R);
  end;
begin
  if Length(A) > 1 then
    QSort(0, High(A));
end;

type
  TCmapSeg = record
    StartCP: LongWord;
    EndCP: LongWord;
    StartGid: LongWord;
  end;

function BuildCmapTable(const AMapCP: TLongWordArray;
  const AMapGid: TWordArray): RawByteString;
var
  Segs, Groups: array of TCmapSeg;
  Has12: Boolean;
  i, NSeg, Length4, NumRec, HeaderLen: Integer;
  Off4, Off12: LongWord;
  CP, G: LongWord;
  B4, B12, Cmap: TByteBuf;
  P2, EntrySel, SearchRange, RangeShift: Integer;

  procedure AddGroup(StartCP, EndCP, StartGid: LongWord);
  begin
    SetLength(Groups, Length(Groups) + 1);
    Groups[High(Groups)].StartCP := StartCP;
    Groups[High(Groups)].EndCP := EndCP;
    Groups[High(Groups)].StartGid := StartGid;
  end;

  procedure AddSeg(StartCP, EndCP, StartGid: LongWord);
  begin
    SetLength(Segs, Length(Segs) + 1);
    Segs[High(Segs)].StartCP := StartCP;
    Segs[High(Segs)].EndCP := EndCP;
    Segs[High(Segs)].StartGid := StartGid;
  end;

var
  k: Integer;
begin
  SetLength(Segs, 0);
  SetLength(Groups, 0);
  Has12 := False;

  for i := 0 to High(AMapCP) do
  begin
    CP := AMapCP[i];
    G := AMapGid[i];
    if CP >= $FFFF then
      Has12 := True;
    if CP > $FFFE then
      Continue;
    if (Length(Segs) > 0) and
       (CP = Segs[High(Segs)].EndCP + 1) and
       (G = Segs[High(Segs)].StartGid + (CP - Segs[High(Segs)].StartCP)) then
      Segs[High(Segs)].EndCP := CP
    else
      AddSeg(CP, CP, G);
  end;

  for i := 0 to High(AMapCP) do
  begin
    CP := AMapCP[i];
    G := AMapGid[i];
    if (Length(Groups) > 0) and
       (CP = Groups[High(Groups)].EndCP + 1) and
       (G = Groups[High(Groups)].StartGid + (CP - Groups[High(Groups)].StartCP)) then
      Groups[High(Groups)].EndCP := CP
    else
      AddGroup(CP, CP, G);
  end;

  // ---- format 4（BMP） ----
  NSeg := Length(Segs) + 1;   // 末尾 0xFFFF 结束段
  if NSeg > 8000 then
    raise ESubsetError.Create('子集 cmap 段数过多');
  Length4 := 16 + 8 * NSeg;
  P2 := 1;
  EntrySel := 0;
  while P2 * 2 <= NSeg do
  begin
    P2 := P2 * 2;
    Inc(EntrySel);
  end;
  SearchRange := P2 * 2;
  RangeShift := NSeg * 2 - SearchRange;
  BufInit(B4);
  BufAddBE16(B4, 4);
  BufAddBE16(B4, Word(Length4));
  BufAddBE16(B4, 0);
  BufAddBE16(B4, Word(NSeg * 2));
  BufAddBE16(B4, Word(SearchRange));
  BufAddBE16(B4, Word(EntrySel));
  BufAddBE16(B4, Word(RangeShift));
  for k := 0 to High(Segs) do
    BufAddBE16(B4, Word(Segs[k].EndCP));
  BufAddBE16(B4, $FFFF);
  BufAddBE16(B4, 0);   // reservedPad
  for k := 0 to High(Segs) do
    BufAddBE16(B4, Word(Segs[k].StartCP));
  BufAddBE16(B4, $FFFF);
  for k := 0 to High(Segs) do
    BufAddBE16(B4, Word((Segs[k].StartGid - Segs[k].StartCP) and $FFFF));
  BufAddBE16(B4, 1);   // 0xFFFF 段：delta=1 指向 .notdef
  for k := 0 to NSeg - 1 do
    BufAddBE16(B4, 0);

  // ---- format 12（非 BMP） ----
  BufInit(B12);
  if Has12 then
  begin
    BufAddBE16(B12, 12);
    BufAddBE16(B12, 0);
    BufAddBE32(B12, 16 + 12 * LongWord(Length(Groups)));
    BufAddBE32(B12, 0);
    BufAddBE32(B12, LongWord(Length(Groups)));
    for k := 0 to High(Groups) do
    begin
      BufAddBE32(B12, Groups[k].StartCP);
      BufAddBE32(B12, Groups[k].EndCP);
      BufAddBE32(B12, Groups[k].StartGid);
    end;
  end;

  // ---- cmap 总表 ----
  NumRec := 2;
  if Has12 then
    Inc(NumRec, 2);
  HeaderLen := 4 + NumRec * 8;
  Off4 := LongWord(HeaderLen);
  Off12 := Off4 + LongWord(B4.Len);
  BufInit(Cmap);
  BufAddBE16(Cmap, 0);
  BufAddBE16(Cmap, Word(NumRec));
  BufAddBE16(Cmap, 0);
  BufAddBE16(Cmap, 3);
  BufAddBE32(Cmap, Off4);
  BufAddBE16(Cmap, 3);
  BufAddBE16(Cmap, 1);
  BufAddBE32(Cmap, Off4);
  if Has12 then
  begin
    BufAddBE16(Cmap, 0);
    BufAddBE16(Cmap, 4);
    BufAddBE32(Cmap, Off12);
    BufAddBE16(Cmap, 3);
    BufAddBE16(Cmap, 10);
    BufAddBE32(Cmap, Off12);
  end;
  BufAddBytes(Cmap, B4.Data, 0, B4.Len);
  if Has12 then
    BufAddBytes(Cmap, B12.Data, 0, B12.Len);
  Result := BufToStr(Cmap);
end;

{ ---------------------------------------------------------------------
  主流程
  --------------------------------------------------------------------- }

function DoSubset(const AData: RawByteString;
  const ACodePoints: array of LongWord; out AMap: TCPGIDPairs): RawByteString;
var
  Tables: TTableRecs;
  HeadIdx, MaxpIdx, HheaIdx, HmtxIdx, CmapIdx, GlyfIdx, LocaIdx: Integer;
  NameIdx, PostIdx, Os2Idx, CvtIdx, FpgmIdx, PrepIdx, GaspIdx: Integer;
  Head, Maxp, Hhea, Hmtx, Cmap, Glyf, Loca: RawByteString;
  NameData, PostData, Os2Data, CvtData, FpgmData, PrepData, GaspData: RawByteString;
  NewHead, NewMaxp, NewHhea, NewPost, NewCmap: RawByteString;
  BufGlyf, BufLoca, BufHmtx: TByteBuf;
  NumGlyphs, OldNumHMetrics, NewCount, QHead: Integer;
  LongLoca: Boolean;
  Kept: array of Boolean;
  NewGid: array of Word;
  Queue: array of Word;
  Cps: TLongWordArray;
  MapCP: TLongWordArray;
  MapGid: TWordArray;
  Lookup: TCmapLookup;
  Comps: TCompRefs;
  GS, GE, StartOut, Adv, Lsb: LongWord;
  CP, G: LongWord;
  GIdx, i, j, N, QLen: Integer;
  Outs: TOutTables;
  Font: TByteBuf;
  HeadOutOff: Integer;
  Adj, Total: LongWord;

  procedure PushGid(AGid: LongWord);
  begin
    if AGid >= LongWord(NumGlyphs) then
      Exit;
    if Kept[AGid] then
      Exit;
    Kept[AGid] := True;
    if QLen >= Length(Queue) then
      SetLength(Queue, QLen * 2 + 16);
    Queue[QLen] := Word(AGid);
    Inc(QLen);
  end;

  procedure AddOut(ATag: LongWord; const AData2: RawByteString);
  begin
    if Length(AData2) = 0 then
      Exit;
    SetLength(Outs, Length(Outs) + 1);
    Outs[High(Outs)].Tag := ATag;
    Outs[High(Outs)].Data := AData2;
  end;

  function Tbl(const ATagText: string): Integer;
  begin
    Result := FindTable(Tables, MkTag(ATagText));
  end;

var
  Tmp: TOutTable;

begin
  Tables := ParseDirectory(AData, 0);
  GlyfIdx := Tbl('glyf');
  LocaIdx := Tbl('loca');
  if (GlyfIdx < 0) or (LocaIdx < 0) then
    raise ESubsetError.Create('不是 TrueType 轮廓字体（缺少 glyf/loca）');
  HeadIdx := Tbl('head');
  MaxpIdx := Tbl('maxp');
  HheaIdx := Tbl('hhea');
  HmtxIdx := Tbl('hmtx');
  CmapIdx := Tbl('cmap');
  if (HeadIdx < 0) or (MaxpIdx < 0) or (HheaIdx < 0) or
     (HmtxIdx < 0) or (CmapIdx < 0) then
    raise ESubsetError.Create('字体缺少必需的表');
  NameIdx := Tbl('name');
  PostIdx := Tbl('post');
  Os2Idx := Tbl('OS/2');
  CvtIdx := Tbl('cvt ');
  FpgmIdx := Tbl('fpgm');
  PrepIdx := Tbl('prep');
  GaspIdx := Tbl('gasp');

  Head := GetTableData(AData, Tables, HeadIdx);
  Maxp := GetTableData(AData, Tables, MaxpIdx);
  Hhea := GetTableData(AData, Tables, HheaIdx);
  Hmtx := GetTableData(AData, Tables, HmtxIdx);
  Cmap := GetTableData(AData, Tables, CmapIdx);
  Glyf := GetTableData(AData, Tables, GlyfIdx);
  Loca := GetTableData(AData, Tables, LocaIdx);
  NameData := GetTableData(AData, Tables, NameIdx);
  PostData := GetTableData(AData, Tables, PostIdx);
  Os2Data := GetTableData(AData, Tables, Os2Idx);
  CvtData := GetTableData(AData, Tables, CvtIdx);
  FpgmData := GetTableData(AData, Tables, FpgmIdx);
  PrepData := GetTableData(AData, Tables, PrepIdx);
  GaspData := GetTableData(AData, Tables, GaspIdx);

  if Length(Head) < 54 then
    raise ESubsetError.Create('head 表长度不足');
  if Length(Maxp) < 6 then
    raise ESubsetError.Create('maxp 表长度不足');
  if Length(Hhea) < 36 then
    raise ESubsetError.Create('hhea 表长度不足');
  LongLoca := BE16(Head, 50) <> 0;
  NumGlyphs := BE16(Maxp, 4);
  if NumGlyphs = 0 then
    raise ESubsetError.Create('字体没有字形');
  OldNumHMetrics := BE16(Hhea, 34);
  if (OldNumHMetrics = 0) or (OldNumHMetrics > NumGlyphs) then
    raise ESubsetError.Create('hhea.numberOfHMetrics 无效');
  if Length(Loca) < (NumGlyphs + 1) * (4 * Ord(LongLoca) + 2 * Ord(not LongLoca)) then
    raise ESubsetError.Create('loca 表长度不足');

  Lookup := ChooseCmap(Cmap);

  // ---- 1. 收集用到的字形（含复合字形组件，传递闭包） ----
  SetLength(Kept, NumGlyphs);
  for i := 0 to NumGlyphs - 1 do
    Kept[i] := False;
  SetLength(Queue, 0);
  QLen := 0;
  PushGid(0);
  for i := 0 to High(ACodePoints) do
  begin
    CP := ACodePoints[i];
    if CP > $10FFFF then
      Continue;
    G := CmapGlyph(Cmap, Lookup, CP);
    if (G > 0) and (G < LongWord(NumGlyphs)) then
      PushGid(G);
  end;

  QHead := 0;
  while QHead < QLen do
  begin
    GIdx := Queue[QHead];
    Inc(QHead);
    GS := LocaOffset(Loca, GIdx, LongLoca);
    GE := LocaOffset(Loca, GIdx + 1, LongLoca);
    if GE < GS then
      raise ESubsetError.Create('loca 表数据异常');
    if GE > LongWord(Length(Glyf)) then
      raise ESubsetError.Create('字形数据越界');
    if (GE > GS) and (GE - GS >= 10) and ((BE16(Glyf, Integer(GS)) and $8000) <> 0) then
    begin
      Comps := ParseCompositeGlyf(Glyf, Integer(GS), Integer(GE));
      for j := 0 to High(Comps) do
      begin
        if Comps[j].Gid >= NumGlyphs then
          raise ESubsetError.Create('复合字形组件序号越界');
        PushGid(Comps[j].Gid);
      end;
    end;
  end;

  // ---- 2. 分配新字形序号（保持原顺序） ----
  SetLength(NewGid, NumGlyphs);
  NewCount := 0;
  for i := 0 to NumGlyphs - 1 do
  begin
    if Kept[i] then
    begin
      NewGid[i] := Word(NewCount);
      Inc(NewCount);
    end
    else
      NewGid[i] := 0;
  end;

  // ---- 3. 重建 glyf / loca（4 字节长格式） ----
  BufInit(BufGlyf);
  BufInit(BufLoca);
  BufAddBE32(BufLoca, 0);
  for i := 0 to NumGlyphs - 1 do
  begin
    if not Kept[i] then
      Continue;
    GS := LocaOffset(Loca, i, LongLoca);
    GE := LocaOffset(Loca, i + 1, LongLoca);
    if (GE < GS) or (GE > LongWord(Length(Glyf))) then
      raise ESubsetError.Create('字形数据越界');
    if GE > GS then
    begin
      StartOut := LongWord(BufGlyf.Len);
      BufAddBytes(BufGlyf, Glyf, Integer(GS), Integer(GE - GS));
      if (GE - GS >= 10) and ((BE16(Glyf, Integer(GS)) and $8000) <> 0) then
      begin
        Comps := ParseCompositeGlyf(Glyf, Integer(GS), Integer(GE));
        for j := 0 to High(Comps) do
          BufSetBE16(BufGlyf, Integer(StartOut) + Comps[j].RelPos,
            NewGid[Comps[j].Gid]);
      end;
      if (BufGlyf.Len mod 4) <> 0 then
        BufAddZeros(BufGlyf, 4 - (BufGlyf.Len mod 4));
    end;
    BufAddBE32(BufLoca, LongWord(BufGlyf.Len));
  end;

  // ---- 4. 重建 hmtx（全部展开为 full metrics） ----
  BufInit(BufHmtx);
  for i := 0 to NumGlyphs - 1 do
  begin
    if not Kept[i] then
      Continue;
    if i < OldNumHMetrics then
    begin
      CheckRange(Hmtx, i * 4, 4);
      Adv := BE16(Hmtx, i * 4);
      Lsb := BE16(Hmtx, i * 4 + 2);
    end
    else
    begin
      CheckRange(Hmtx, (OldNumHMetrics - 1) * 4, 2);
      Adv := BE16(Hmtx, (OldNumHMetrics - 1) * 4);
      CheckRange(Hmtx, OldNumHMetrics * 4 + (i - OldNumHMetrics) * 2, 2);
      Lsb := BE16(Hmtx, OldNumHMetrics * 4 + (i - OldNumHMetrics) * 2);
    end;
    BufAddBE16(BufHmtx, Word(Adv));
    BufAddBE16(BufHmtx, Word(Lsb));
  end;

  // ---- 5. 重建 cmap：保留实际用到的码点 -> 新字形号 ----
  SetLength(Cps, Length(ACodePoints));
  N := 0;
  for i := 0 to High(ACodePoints) do
    if ACodePoints[i] <= $10FFFF then
    begin
      Cps[N] := ACodePoints[i];
      Inc(N);
    end;
  SetLength(Cps, N);
  SortLongWords(Cps);
  // 去重
  N := 0;
  for i := 0 to High(Cps) do
    if (N = 0) or (Cps[i] <> Cps[N - 1]) then
    begin
      Cps[N] := Cps[i];
      Inc(N);
    end;
  SetLength(Cps, N);

  SetLength(MapCP, 0);
  SetLength(MapGid, 0);
  for i := 0 to High(Cps) do
  begin
    CP := Cps[i];
    if (CP >= $D800) and (CP <= $DFFF) then
      Continue;
    G := CmapGlyph(Cmap, Lookup, CP);
    if (G = 0) or (G >= LongWord(NumGlyphs)) or (not Kept[G]) then
      Continue;
    SetLength(MapCP, Length(MapCP) + 1);
    SetLength(MapGid, Length(MapGid) + 1);
    MapCP[High(MapCP)] := CP;
    MapGid[High(MapGid)] := NewGid[G];
  end;
  NewCmap := BuildCmapTable(MapCP, MapGid);

  // ---- 5b. 输出码点 -> 子集 GID 映射（供 PDF Identity-H 使用） ----
  SetLength(AMap, Length(MapCP));
  for i := 0 to High(MapCP) do
  begin
    AMap[i].CodePoint := MapCP[i];
    AMap[i].GID := MapGid[i];
  end;

  // ---- 6. head / hhea / maxp / post ----
  NewHead := Copy(Head, 1, 54);
  StrSetBE32(NewHead, 8, 0);        // checkSumAdjustment 最后回填
  StrSetBE16(NewHead, 50, 1);       // indexToLocFormat = long

  NewMaxp := Maxp;
  StrSetBE16(NewMaxp, 4, Word(NewCount));

  NewHhea := Hhea;
  StrSetBE16(NewHhea, 34, Word(NewCount));

  if Length(PostData) >= 32 then
    NewPost := Copy(PostData, 1, 32)
  else
    NewPost := StringOfChar(#0, 32);
  StrSetBE32(NewPost, 0, $00030000);  // post format 3.0（无字形名）

  // ---- 7. 组装输出表 ----
  SetLength(Outs, 0);
  AddOut(MkTag('OS/2'), Os2Data);
  AddOut(MkTag('cmap'), NewCmap);
  AddOut(MkTag('cvt '), CvtData);
  AddOut(MkTag('fpgm'), FpgmData);
  AddOut(MkTag('gasp'), GaspData);
  AddOut(MkTag('glyf'), BufToStr(BufGlyf));
  AddOut(MkTag('head'), NewHead);
  AddOut(MkTag('hhea'), NewHhea);
  AddOut(MkTag('hmtx'), BufToStr(BufHmtx));
  AddOut(MkTag('loca'), BufToStr(BufLoca));
  AddOut(MkTag('maxp'), NewMaxp);
  AddOut(MkTag('name'), NameData);
  AddOut(MkTag('post'), NewPost);
  AddOut(MkTag('prep'), PrepData);

  // 按 tag 升序排列
  for i := 1 to High(Outs) do
  begin
    Tmp := Outs[i];
    j := i - 1;
    while (j >= 0) and (Outs[j].Tag > Tmp.Tag) do
    begin
      Outs[j + 1] := Outs[j];
      Dec(j);
    end;
    Outs[j + 1] := Tmp;
  end;

  // ---- 8. 写 sfnt 文件头、表目录与表数据 ----
  BufInit(Font);
  BufAddBE32(Font, $00010000);
  BufAddBE16(Font, Word(Length(Outs)));
  N := Length(Outs);
  if N = 0 then
    raise ESubsetError.Create('子集字体没有表');
  i := 1;
  j := 0;
  while i * 2 <= N do
  begin
    i := i * 2;
    Inc(j);
  end;
  BufAddBE16(Font, Word(i * 16));
  BufAddBE16(Font, Word(j));
  BufAddBE16(Font, Word(N * 16 - i * 16));
  BufAddZeros(Font, N * 16);   // 目录占位

  HeadOutOff := -1;
  for i := 0 to N - 1 do
  begin
    if (Font.Len mod 4) <> 0 then
      BufAddZeros(Font, 4 - (Font.Len mod 4));
    StartOut := LongWord(Font.Len);
    Total := ChecksumOf(Outs[i].Data, 0, Length(Outs[i].Data));
    BufAddBytes(Font, Outs[i].Data, 0, Length(Outs[i].Data));
    if (Font.Len mod 4) <> 0 then
      BufAddZeros(Font, 4 - (Font.Len mod 4));
    CheckRange(Font.Data, 12 + i * 16, 16);
    StrSetBE32(Font.Data, 12 + i * 16, Outs[i].Tag);
    StrSetBE32(Font.Data, 12 + i * 16 + 4, Total);
    StrSetBE32(Font.Data, 12 + i * 16 + 8, StartOut);
    StrSetBE32(Font.Data, 12 + i * 16 + 12, LongWord(Length(Outs[i].Data)));
    if Outs[i].Tag = MkTag('head') then
      HeadOutOff := Integer(StartOut);
  end;

  if HeadOutOff >= 0 then
  begin
    Total := ChecksumOf(Font.Data, 0, Font.Len);
    Adj := $B1B0AFBA - Total;
    StrSetBE32(Font.Data, HeadOutOff + 8, Adj);
  end;

  Result := BufToStr(Font);
end;

{ ---------------------------------------------------------------------
  对外接口
  --------------------------------------------------------------------- }

function IsTrueTypeOutline(const AData: RawByteString): Boolean;
var
  Tables: TTableRecs;
begin
  Result := False;
  try
    Tables := ParseDirectory(AData, 0);
    Result := (FindTable(Tables, MkTag('glyf')) >= 0) and
              (FindTable(Tables, MkTag('loca')) >= 0);
  except
    Result := False;
  end;
end;

function SubsetTrueTypeFont(const AData: RawByteString;
  const ACodePoints: array of LongWord; out AMap: TCPGIDPairs): RawByteString;
begin
  Result := AData;
  SetLength(AMap, 0);
  try
    Result := DoSubset(AData, ACodePoints, AMap);
  except
    on E: ESubsetError do
      Result := AData;
    on E: Exception do
      Result := AData;
  end;
end;

end.
