unit Arm.Simd;

// The rest of Advanced SIMD and of the scalar floating point instructions: whole classes of the
// encoding, lane by lane. Arm.Cpu has the forms that Puy runs most and asks here for the others.
// Not here: the cryptographic extension, half precision, and the estimates (FRECPE, FRSQRTE).

{$R-}
{$Q-}

interface

type
  TSimd = class(TRefObject)
  private
    // The registers of the CPU, shared with it
    X: TArray<Int64>;
    VLow: TArray<Int64>;
    VHigh: TArray<Int64>;
    // The result before it goes to a register
    FLow: Int64;
    FHigh: Int64;
    // The fields that most classes have
    FRd: Integer;
    FRn: Integer;
    FRm: Integer;
    FQuad: Integer;
    FU: Boolean;
    FSize: Integer;
    FIsScalar: Boolean;
    FLanes: Integer;

    function Lane(R, Size, Index: Integer): Int64;
    // With its sign
    function SignedLane(R, Size, Index: Integer): Int64;
    // As the instruction asks: signed unless U
    function Element(R, Size, Index: Integer): Int64;
    procedure SetLane(Size, Index: Integer; Value: Int64);
    // Writes the result; the upper half is zero for a short vector and a scalar
    procedure Finish;
    function FloatLane(R, Index: Integer; IsDouble: Boolean): Int64;
    procedure SetFloatLane(Index: Integer; Bits: Int64; IsDouble: Boolean);

    function ThreeSame(W: Int64): Boolean;
    function ThreeSameFloat(Op: Integer): Boolean;
    function ThreeDifferent(W: Int64): Boolean;
    function TwoMisc(W: Int64): Boolean;
    function TwoMiscFloat(Op: Integer): Boolean;
    function AcrossLanes(W: Int64): Boolean;
    function Pairwise(W: Int64): Boolean;
    function ShiftImmediate(W: Int64): Boolean;
    function ByElement(W: Int64): Boolean;
    function Permute(W: Int64): Boolean;
    function Lookup(W: Int64): Boolean;
    function SignedMove(W: Int64): Boolean;
    function FloatImmediate(W: Int64): Boolean;
    function ScalarFloat(W: Int64): Boolean;
    function ToAndFromGeneral(W: Int64): Boolean;
    function MultiplyAddScalar(W: Int64): Boolean;
  public
    constructor Create(const AX, AVLow, AVHigh: TArray<Int64>);
    // False: no instruction that is here
    function Run(W: Int64): Boolean;
  end;

implementation

uses
  Arm.Floats;

constructor TSimd.Create(const AX, AVLow, AVHigh: TArray<Int64>);
begin
  inherited Create;
  X := AX;
  VLow := AVLow;
  VHigh := AVHigh;
end;

function TSimd.Lane(R, Size, Index: Integer): Int64;
begin
  if Size = 3 then
  begin
    if Index = 0 then
      Exit(VLow[R]);
    Exit(VHigh[R]);
  end;
  var At := Index shl (3 + Size);
  if At < 64 then
    Result := VLow[R] shr At
  else
    Result := VHigh[R] shr (At - 64);
  Result := Result and Ones(8 shl Size);
end;

function TSimd.SignedLane(R, Size, Index: Integer): Int64;
begin
  Result := SignExtend(Lane(R, Size, Index), 8 shl Size);
end;

function TSimd.Element(R, Size, Index: Integer): Int64;
begin
  Result := Lane(R, Size, Index);
  if not FU then
    Result := SignExtend(Result, 8 shl Size);
end;

procedure TSimd.SetLane(Size, Index: Integer; Value: Int64);
begin
  if Size = 3 then
  begin
    if Index = 0 then
      FLow := Value
    else
      FHigh := Value;
    Exit;
  end;
  var At := Index shl (3 + Size);
  var Mask := Ones(8 shl Size);
  Value := Value and Mask;
  if At < 64 then
    FLow := (FLow and not (Mask shl At)) or (Value shl At)
  else
    FHigh := (FHigh and not (Mask shl (At - 64))) or (Value shl (At - 64));
end;

procedure TSimd.Finish;
begin
  VLow[FRd] := FLow;
  if FQuad <> 0 then
    VHigh[FRd] := FHigh
  else
    VHigh[FRd] := 0;
end;

function TSimd.FloatLane(R, Index: Integer; IsDouble: Boolean): Int64;
begin
  if IsDouble then
    Exit(Lane(R, 3, Index));
  Result := Widen(Lane(R, 2, Index));
end;

procedure TSimd.SetFloatLane(Index: Integer; Bits: Int64; IsDouble: Boolean);
begin
  if IsDouble then
    SetLane(3, Index, Bits)
  else
    SetLane(2, Index, Narrow(Bits));
end;

function TSimd.Run(W: Int64): Boolean;
begin
  FRd := Integer(W and 31);
  FRn := Integer((W shr 5) and 31);
  FRm := Integer((W shr 16) and 31);
  FU := (W and $20000000) <> 0;
  FSize := Integer((W shr 22) and 3);
  FIsScalar := (W and $10000000) <> 0;
  FQuad := Integer((W shr 30) and 1);
  FLanes := (8 shl FQuad) shr FSize;
  FLow := 0;
  FHigh := 0;
  if (W and $5F000000) = $1E000000 then
    Exit(ScalarFloat(W));
  if (W and $FF000000) = $1F000000 then
    Exit(MultiplyAddScalar(W));
  if ((W and $80000000) <> 0) or (FIsScalar and (FQuad = 0)) then
    Exit(False);
  if FIsScalar then
  begin
    FQuad := 0;
    FLanes := 1;
  end;
  if (W and $0F000000) = $0E000000 then
  begin
    if (W and $200400) = $200400 then
      Exit(ThreeSame(W));
    if (W and $200C00) = $200000 then
      Exit(ThreeDifferent(W));
    if (W and $3E0C00) = $200800 then
      Exit(TwoMisc(W));
    if (W and $3E0C00) = $300800 then
    begin
      if FIsScalar then
        Exit(Pairwise(W));
      Exit(AcrossLanes(W));
    end;
    if FIsScalar or FU then
      Exit(False);
    if (W and $208C00) = $000800 then
      Exit(Permute(W));
    if (W and $E08C00) = 0 then
      Exit(Lookup(W));
    if (W and $E0FC00) = $002C00 then
      Exit(SignedMove(W));
    Exit(False);
  end;
  if (W and $0F000000) <> $0F000000 then
    Exit(False);
  if (W and $400) = 0 then
    Exit(ByElement(W));
  if (W and $800000) <> 0 then
    Exit(False);
  if (W and $780000) = 0 then
    Exit(FloatImmediate(W));
  Result := ShiftImmediate(W);
end;

{ Three registers of the same kind }

// Into the range of a lane; Value has more bits than that, or is exact
function Saturate(Value: Int64; Bits: Integer; IsUnsigned: Boolean): Int64;
begin
  var Lowest: Int64 := 0;
  var Highest := Ones(Bits);
  if not IsUnsigned then
  begin
    Highest := Ones(Bits - 1);
    Lowest := -Highest - 1;
  end;
  Result := Value;
  if Value < Lowest then
    Result := Lowest
  else if Value > Highest then
    Result := Highest;
end;

// A + B or A - B of 64 bits
function Saturate64(A, B: Int64; IsSubtraction, IsUnsigned: Boolean): Int64;
begin
  if IsSubtraction then
    Result := A - B
  else
    Result := A + B;
  if IsUnsigned then
  begin
    if IsSubtraction and (UInt64(A) < UInt64(B)) then
      Result := 0
    else if not IsSubtraction and (UInt64(Result) < UInt64(A)) then
      Result := -1;
    Exit;
  end;
  var Other := B;
  if IsSubtraction then
    Other := not B;
  if ((A xor Result) and (Other xor Result)) < 0 then
  begin
    if A < 0 then
      Result := TopBit
    else
      Result := Magnitude;
  end;
end;

// Value, which has Bits bits with or without a sign, times 2 to the power of Shift
function ShiftLane(
  Value: Int64;
  Shift, Bits: Integer;
  IsUnsigned, IsRounding, IsSaturating: Boolean
): Int64;
begin
  if Shift >= 0 then
  begin
    if not IsSaturating then
    begin
      if Shift >= 64 then
        Exit(0);
      Exit(Value shl Shift);
    end;
    if Value = 0 then
      Exit(0);
    var Highest := Ones(Bits);
    if not IsUnsigned then
      Highest := Ones(Bits - 1);
    // Whether the shift back gives the same value
    if Shift < Bits then
    begin
      if IsUnsigned then
      begin
        if UInt64(Value) <= UInt64(Highest shr Shift) then
          Exit(Value shl Shift);
      end
      else if (Value <= (Highest shr Shift)) and
          (Value >= (-Highest - 1).ShiftRightArithmetic(Shift)) then
        Exit(Value shl Shift);
    end;
    if not IsUnsigned and (Value < 0) then
      Exit(-Highest - 1);
    Exit(Highest);
  end;
  var Down := -Shift;
  if Down > 64 then
  begin
    if not IsUnsigned and (Value < 0) and not IsRounding then
      Exit(-1);
    Exit(0);
  end;
  // The bit below the last one that stays
  var Carry := (Value shr (Down - 1)) and 1;
  if not IsUnsigned and (Down = 64) then
    Carry := Value shr 63;
  if Down = 64 then
  begin
    Result := 0;
    if not IsUnsigned and (Value < 0) then
      Result := -1;
  end
  else if IsUnsigned then
    Result := Value shr Down
  else
    Result := Value.ShiftRightArithmetic(Down);
  if IsRounding then
    Result := Result + Carry;
end;

// SQDMULH, SQRDMULH of lanes with their signs
function DoublingHigh(A, B: Int64; Bits: Integer; IsRounding: Boolean): Int64;
begin
  var P := A * B;
  if IsRounding then
    P := P + (Int64(1) shl (Bits - 2));
  Result := Saturate(P.ShiftRightArithmetic(Bits - 1), Bits, False);
end;

function PolynomialProduct(A, B: Int64): Int64;
begin
  Result := 0;
  for var I := 0 to 7 do
    if (B shr I) and 1 <> 0 then
      Result := Result xor (A shl I);
end;

function TSimd.ThreeSame(W: Int64): Boolean;
begin
  var Op := Integer((W shr 11) and 31);
  if Op >= 24 then
    Exit(ThreeSameFloat(Op));
  if Op = 3 then
  begin
    // The other forms of the class are in Arm.Cpu
    if FIsScalar then
      Exit(False);
    var M0 := VLow[FRm];
    var M1 := VHigh[FRm];
    if not FU and (FSize = 3) then
    begin
      FLow := VLow[FRn] or not M0; // ORN
      FHigh := VHigh[FRn] or not M1;
    end
    else if FU and (FSize = 3) then
    begin
      FLow := (VLow[FRd] and M0) or (VLow[FRn] and not M0); // BIF
      FHigh := (VHigh[FRd] and M1) or (VHigh[FRn] and not M1);
    end
    else
      Exit(False);
    Finish;
    Exit(True);
  end;
  var IsSaturating := (Op = 1) or (Op = 5) or (Op = 9) or (Op = 11) or (Op = 22);
  if FIsScalar then
  begin
    if not IsSaturating and ((FSize < 3) or not (Op in [6, 7, 8, 10, 16, 17])) then
      Exit(False);
  end
  else if (FSize = 3) and (FQuad = 0) then
    Exit(False);
  if (FSize = 3) and (Op in [0, 2, 4, 12, 13, 14, 15, 18, 19, 20, 21, 22]) then
    Exit(False);
  if (Op = 22) and (FSize = 0) then
    Exit(False);
  if (Op = 19) and FU and (FSize <> 0) then
    Exit(False);
  if (Op = 23) and FU then
    Exit(False);
  var Bits := 8 shl FSize;
  for var I := 0 to FLanes - 1 do
  begin
    var A: Int64;
    var B: Int64;
    if Op in [20, 21, 23] then
    begin
      // The pairs of Vn, then those of Vm
      var R := FRn;
      var At := I * 2;
      if At >= FLanes then
      begin
        R := FRm;
        At := At - FLanes;
      end;
      A := Element(R, FSize, At);
      B := Element(R, FSize, At + 1);
    end
    else
    begin
      A := Element(FRn, FSize, I);
      B := Element(FRm, FSize, I);
    end;
    var R: Int64 := 0;
    case Op of
      0:
        R := (A + B).ShiftRightArithmetic(1);
      1, 5:
        if FSize = 3 then
          R := Saturate64(A, B, Op = 5, FU)
        else if Op = 1 then
          R := Saturate(A + B, Bits, FU)
        else
          R := Saturate(A - B, Bits, FU);
      2:
        R := (A + B + 1).ShiftRightArithmetic(1);
      4:
        R := (A - B).ShiftRightArithmetic(1);
      6:
        if FU then
          R := -Ord(UInt64(A) > UInt64(B))
        else
          R := -Ord(A > B);
      7:
        if FU then
          R := -Ord(UInt64(A) >= UInt64(B))
        else
          R := -Ord(A >= B);
      8, 9, 10, 11:
        R := ShiftLane(A, Integer(SignExtend(Lane(FRm, FSize, I), 8)), Bits, FU, Op >= 10, Odd(Op));
      12, 20:
      begin
        R := A;
        if B > A then
          R := B;
      end;
      13, 21:
      begin
        R := A;
        if B < A then
          R := B;
      end;
      14, 15:
      begin
        R := Abs(A - B);
        if Op = 15 then
          R := R + Lane(FRd, FSize, I);
      end;
      16:
        if FU then
          R := A - B
        else
          R := A + B;
      17:
        if FU then
          R := -Ord(A = B)
        else
          R := -Ord((A and B) <> 0);
      18:
        if FU then
          R := Lane(FRd, FSize, I) - A * B
        else
          R := Lane(FRd, FSize, I) + A * B;
      19:
        if FU then
          R := PolynomialProduct(A, B)
        else
          R := A * B;
      22:
        R := DoublingHigh(SignedLane(FRn, FSize, I), SignedLane(FRm, FSize, I), Bits, FU);
      23:
        R := A + B;
    end;
    SetLane(FSize, I, R);
  end;
  Finish;
  Result := True;
end;

// The value of a comparison of doubles. Kind: 0 equal, 1 greater or equal, 2 greater
function CompareFloats(A, B: Int64; Kind: Integer): Int64;
begin
  if IsNanBits(A) or IsNanBits(B) then
    Exit(0);
  var X := ToDouble(A);
  var Y := ToDouble(B);
  var Holds: Boolean;
  if Kind = 0 then
    Holds := X = Y
  else if Kind = 1 then
    Holds := X >= Y
  else
    Holds := X > Y;
  Result := -Ord(Holds);
end;

function IsInfiniteTimesZero(A, B: Int64): Boolean;
begin
  A := A and Magnitude;
  B := B and Magnitude;
  Result := ((A = Infinity_) and (B = 0)) or ((B = Infinity_) and (A = 0));
end;

// FMULX
function MultiplyExtended(A, B: Int64): Int64;
begin
  if IsInfiniteTimesZero(A, B) then
    Exit(((A xor B) and TopBit) or $4000000000000000);
  Result := Arithmetic(0, A, B);
end;

function TSimd.ThreeSameFloat(Op: Integer): Boolean;
begin
  var IsDouble := (FSize and 1) <> 0;
  var IsSecond := FSize >= 2;
  var Kind := Op - 24;
  if FU then
    Inc(Kind, 16);
  if IsSecond then
    Inc(Kind, 8);
  // Which there are: without U 0 to 7 and 8, 9, 10, 14, 15; with U 16 to 23 without 17 and 25 ...
  if not (Kind in
      [0, 1, 2, 3, 4, 6, 7, 8, 9, 10, 14, 15, 16, 18, 19, 20, 21, 22, 23, 24, 26, 28, 29, 30]) then
    Exit(False);
  if FIsScalar then
  begin
    if not (Kind in [3, 4, 7, 15, 20, 21, 26, 28, 29]) then
      Exit(False);
  end
  else
  begin
    if IsDouble and (FQuad = 0) then
      Exit(False);
    FLanes := (2 shl FQuad) shr Ord(IsDouble);
  end;
  for var I := 0 to FLanes - 1 do
  begin
    var A: Int64;
    var B: Int64;
    if Kind in [16, 18, 22, 24, 30] then
    begin
      // The pairs of Vn, then those of Vm
      var R := FRn;
      var At := I * 2;
      if At >= FLanes then
      begin
        R := FRm;
        At := At - FLanes;
      end;
      A := FloatLane(R, At, IsDouble);
      B := FloatLane(R, At + 1, IsDouble);
    end
    else
    begin
      A := FloatLane(FRn, I, IsDouble);
      B := FloatLane(FRm, I, IsDouble);
    end;
    var Size := 2 + Ord(IsDouble);
    case Kind of
      0, 16:
        SetFloatLane(I, Extreme(A, B, 1, True), IsDouble);
      8, 24:
        SetFloatLane(I, Extreme(A, B, -1, True), IsDouble);
      6, 22:
        SetFloatLane(I, Extreme(A, B, 1, False), IsDouble);
      14, 30:
        SetFloatLane(I, Extreme(A, B, -1, False), IsDouble);
      1:
        SetLane(Size, I, MultiplyAdd(FloatLane(FRd, I, IsDouble), A, B, IsDouble));
      9:
        SetLane(Size, I, MultiplyAdd(FloatLane(FRd, I, IsDouble), A xor TopBit, B, IsDouble));
      2, 18:
        SetFloatLane(I, Arithmetic(2, A, B), IsDouble);
      10:
        SetFloatLane(I, Arithmetic(3, A, B), IsDouble);
      26:
        SetFloatLane(I, Arithmetic(3, A, B) and Magnitude, IsDouble);
      3:
        SetFloatLane(I, MultiplyExtended(A, B), IsDouble);
      19:
        SetFloatLane(I, Arithmetic(0, A, B), IsDouble);
      23:
        SetFloatLane(I, Arithmetic(1, A, B), IsDouble);
      4:
        SetLane(Size, I, CompareFloats(A, B, 0));
      20:
        SetLane(Size, I, CompareFloats(A, B, 1));
      28:
        SetLane(Size, I, CompareFloats(A, B, 2));
      21:
        SetLane(Size, I, CompareFloats(A and Magnitude, B and Magnitude, 1));
      29:
        SetLane(Size, I, CompareFloats(A and Magnitude, B and Magnitude, 2));
      7:
        // FRECPS: 2 - A * B
        if IsInfiniteTimesZero(A, B) then
          SetFloatLane(I, $4000000000000000, IsDouble)
        else
          SetLane(Size, I, MultiplyAdd($4000000000000000, A xor TopBit, B, IsDouble));
      15:
        Exit(False); // FRSQRTS
    end;
  end;
  Finish;
  Result := True;
end;

{ Three registers of different widths }

// The doubled product of two lanes with their signs, into twice the bits
function DoublingLong(A, B: Int64; Bits: Integer): Int64;
begin
  if Bits = 32 then
  begin
    if (A = B) and (A = -$80000000) then
      Exit(Magnitude);
    Exit(A * B * 2);
  end;
  Result := Saturate(A * B * 2, Bits * 2, False);
end;

function AddWithSaturation(A, B: Int64; IsSubtraction: Boolean; Bits: Integer): Int64;
begin
  if Bits = 64 then
    Exit(Saturate64(A, B, IsSubtraction, False));
  if IsSubtraction then
    B := -B;
  Result := Saturate(A + B, Bits, False);
end;

function TSimd.ThreeDifferent(W: Int64): Boolean;
begin
  var Op := Integer((W shr 12) and 15);
  if (FSize = 3) or (Op = 15) then
    Exit(False);
  if (Op in [9, 11, 13]) and (FU or (FSize = 0)) then
    Exit(False);
  if (Op = 14) and (FU or (FSize <> 0)) then
    Exit(False);
  if FIsScalar and not (Op in [9, 11, 13]) then
    Exit(False);
  var Count := 8 shr FSize;
  var First := FQuad * Count;
  if FIsScalar then
    Count := 1;
  var Bits := 8 shl FSize;
  if (Op = 4) or (Op = 6) then
  begin
    // ADDHN, RADDHN, SUBHN, RSUBHN: the upper halves of the sums
    if FQuad <> 0 then
      FLow := VLow[FRd];
    for var I := 0 to Count - 1 do
    begin
      var R := Lane(FRn, FSize + 1, I);
      if Op = 4 then
        R := R + Lane(FRm, FSize + 1, I)
      else
        R := R - Lane(FRm, FSize + 1, I);
      if FU then
        R := R + (Int64(1) shl (Bits - 1));
      SetLane(FSize, First + I, R shr Bits);
    end;
    Finish;
    Exit(True);
  end;
  for var I := 0 to Count - 1 do
  begin
    var B := Element(FRm, FSize, First + I);
    var A: Int64;
    if (Op = 1) or (Op = 3) then
      A := Lane(FRn, FSize + 1, I)
    else
      A := Element(FRn, FSize, First + I);
    var D := Lane(FRd, FSize + 1, I);
    var R: Int64 := 0;
    case Op of
      0, 1:
        R := A + B;
      2, 3:
        R := A - B;
      5:
        R := D + Abs(A - B);
      7:
        R := Abs(A - B);
      8:
        R := D + A * B;
      9, 11:
        R := AddWithSaturation(
          SignExtend(D, Bits * 2),
          DoublingLong(A, B, Bits),
          Op = 11,
          Bits * 2
        );
      10:
        R := D - A * B;
      12:
        R := A * B;
      13:
        R := DoublingLong(A, B, Bits);
      14:
        R := PolynomialProduct(A and 255, B and 255);
    end;
    SetLane(FSize + 1, I, R);
  end;
  if not FIsScalar then
    FQuad := 1;
  Finish;
  Result := True;
end;

{ Two registers }

function TSimd.TwoMisc(W: Int64): Boolean;
begin
  var Op := Integer((W shr 12) and 31);
  if (Op in [12, 13, 14, 15, 22, 23, 24, 25, 26, 27, 28, 29, 31]) then
    Exit(TwoMiscFloat(Op));
  var Bits := 8 shl FSize;
  if Op in [18, 20] then
  begin
    // XTN, SQXTUN, SQXTN, UQXTN
    if (FSize = 3) or (FIsScalar and (Op = 18) and not FU) then
      Exit(False);
    var Count := 8 shr FSize;
    if FIsScalar then
      Count := 1;
    var First := FQuad * Count;
    if FQuad <> 0 then
      FLow := VLow[FRd];
    for var I := 0 to Count - 1 do
    begin
      var V := Lane(FRn, FSize + 1, I);
      if (Op = 20) and FU then
      begin
        if (V < 0) or (V > Ones(Bits)) then
          V := Ones(Bits);
      end
      else if (Op = 20) or FU then
        V := Saturate(SignExtend(V, Bits * 2), Bits, FU);
      SetLane(FSize, First + I, V);
    end;
    Finish;
    Exit(True);
  end;
  if Op = 19 then
  begin
    // SHLL
    if FIsScalar or not FU or (FSize = 3) then
      Exit(False);
    var Count := 8 shr FSize;
    for var I := 0 to Count - 1 do
      SetLane(FSize + 1, I, Lane(FRn, FSize, FQuad * Count + I) shl Bits);
    FQuad := 1;
    Finish;
    Exit(True);
  end;
  if FIsScalar then
  begin
    if not (Op in [3, 7]) and ((FSize < 3) or not (Op in [8, 9, 10, 11])) then
      Exit(False);
  end
  else if (FSize = 3) and ((FQuad = 0) or (Op <= 2) or (Op in [4, 5, 6])) then
    Exit(False);
  case Op of
    0, 1:
    begin
      // REV64, REV32, REV16
      var Group := 8;
      if Op = 1 then
        Group := 2
      else if FU then
        Group := 4;
      if ((Op = 1) and FU) or ((1 shl FSize) >= Group) then
        Exit(False);
      var Flip := (Group shr FSize) - 1;
      for var I := 0 to FLanes - 1 do
        SetLane(FSize, I xor Flip, Lane(FRn, FSize, I));
    end;
    2, 6:
      // SADDLP, UADDLP, SADALP, UADALP
      for var I := 0 to FLanes div 2 - 1 do
      begin
        var V := Element(FRn, FSize, I * 2) + Element(FRn, FSize, I * 2 + 1);
        if Op = 6 then
          V := V + Lane(FRd, FSize + 1, I);
        SetLane(FSize + 1, I, V);
      end;
    5:
    begin
      // CNT, NOT, RBIT
      if (FSize > 1) or (not FU and (FSize = 1)) then
        Exit(False);
      var Bytes := 8 shl FQuad;
      for var I := 0 to Bytes - 1 do
      begin
        var V := Lane(FRn, 0, I);
        var R: Int64 := 0;
        if FU and (FSize = 0) then
          R := not V
        else
          for var J := 0 to 7 do
            if (V shr J) and 1 <> 0 then
            begin
              if FU then
                R := R or (Int64($80) shr J)
              else
                Inc(R);
            end;
        SetLane(0, I, R);
      end;
    end;
    3, 4, 7, 8, 9, 10, 11:
      for var I := 0 to FLanes - 1 do
      begin
        var V := SignedLane(FRn, FSize, I);
        var R: Int64 := 0;
        case Op of
          3:
          begin
            // SUQADD: a number without a sign to one with it; USQADD: the other way round
            var D := Lane(FRd, FSize, I);
            if FU then
            begin
              if FSize < 3 then
                R := Saturate(D + V, Bits, True)
              else if V >= 0 then
                R := Saturate64(D, V, False, True)
              else
                R := Saturate64(D, -V, True, True);
            end
            else if FSize < 3 then
              R := Saturate(SignExtend(D, Bits) + Lane(FRn, FSize, I), Bits, False)
            else
            begin
              R := D + V;
              // V counts as a number without a sign, so the sum only goes up
              if (V < 0) and (D >= 0) or (R < D) then
                R := Magnitude;
            end;
          end;
          4:
            if FU then
              R := CountLeadingZeros(V and Ones(Bits), Bits)
            else
              R := CountLeadingZeros((V xor V.ShiftRightArithmetic(1)) and Ones(Bits), Bits) - 1;
          7:
          begin
            // SQABS, SQNEG
            R := V;
            if FU or (V < 0) then
              R := -V;
            if (V < 0) and (V = -Ones(Bits - 1) - 1) then
              R := Ones(Bits - 1);
          end;
          8:
            if FU then
              R := -Ord(V >= 0)
            else
              R := -Ord(V > 0);
          9:
            if FU then
              R := -Ord(V <= 0)
            else
              R := -Ord(V = 0);
          10:
          begin
            if FU then
              Exit(False);
            R := -Ord(V < 0);
          end;
          11:
          begin
            R := V;
            if FU or (V < 0) then
              R := -V;
          end;
        end;
        SetLane(FSize, I, R);
      end;
  else
    Exit(False);
  end;
  Finish;
  Result := True;
end;

function TSimd.TwoMiscFloat(Op: Integer): Boolean;
begin
  var IsDouble := (FSize and 1) <> 0;
  var IsSecond := FSize >= 2;
  if (Op = 22) or (Op = 23) then
  begin
    // FCVTN, FCVTL between singles and doubles
    if FIsScalar or FU or (FSize <> 1) then
      Exit(False);
    if Op = 22 then
    begin
      if FQuad <> 0 then
        FLow := VLow[FRd];
      for var I := 0 to 1 do
      begin
        var V := Lane(FRn, 3, I);
        if IsNanBits(V) then
          V := V or QuietBit;
        SetLane(2, FQuad * 2 + I, Narrow(V));
      end;
      Finish;
      Exit(True);
    end;
    for var I := 0 to 1 do
    begin
      var V := Widen(Lane(FRn, 2, FQuad * 2 + I));
      if IsNanBits(V) then
        V := V or QuietBit;
      SetLane(3, I, V);
    end;
    FQuad := 1;
    Finish;
    Exit(True);
  end;
  if FIsScalar then
  begin
    if Op in [15, 24, 25, 31] then
      Exit(False);
  end
  else
  begin
    if IsDouble and (FQuad = 0) then
      Exit(False);
    FLanes := (2 shl FQuad) shr Ord(IsDouble);
  end;
  var Size := 2 + Ord(IsDouble);
  var Bits := 8 shl Size;
  for var I := 0 to FLanes - 1 do
  begin
    var V := FloatLane(FRn, I, IsDouble);
    case Op of
      12, 13, 14:
      begin
        // The comparisons with 0
        if not IsSecond or ((Op = 14) and FU) then
          Exit(False);
        if Op = 12 then
          SetLane(Size, I, CompareFloats(V, 0, 2 - Ord(FU)))
        else if (Op = 13) and not FU then
          SetLane(Size, I, CompareFloats(V, 0, 0))
        else if Op = 13 then
          SetLane(Size, I, CompareFloats(0, V, 1))
        else
          SetLane(Size, I, CompareFloats(0, V, 2));
      end;
      15:
      begin
        // FABS, FNEG: not arithmetic, a NaN stays as it is
        if not IsSecond then
          Exit(False);
        var Top := Int64(1) shl (Bits - 1);
        if FU then
          SetLane(Size, I, Lane(FRn, Size, I) xor Top)
        else
          SetLane(Size, I, Lane(FRn, Size, I) and not Top);
      end;
      24, 25:
      begin
        // The FRINT instructions
        var Mode: Integer;
        if Op = 24 then
        begin
          if IsSecond and FU then
            Exit(False);
          Mode := 0;
          if FU then
            Mode := 4
          else if IsSecond then
            Mode := 1;
        end
        else if IsSecond and not FU then
          Mode := 3
        else if not FU then
          Mode := 2
        else
          Mode := 0;
        SetFloatLane(I, RoundBits(V, Mode), IsDouble);
      end;
      26, 27, 28:
      begin
        // FCVTNS to FCVTAU
        var Mode: Integer;
        if Op = 28 then
        begin
          if IsSecond then
            Exit(False); // the estimates
          Mode := 4;
        end
        else if Op = 26 then
          Mode := Ord(IsSecond)
        else
          Mode := 2 + Ord(IsSecond);
        SetLane(Size, I, ToInteger(RoundBits(V, Mode), not FU, Bits));
      end;
      29:
      begin
        if IsSecond then
          Exit(False);
        SetLane(Size, I, FromFixed(Element(FRn, Size, I), not FU, 0, IsDouble));
      end;
      31:
      begin
        if not FU or not IsSecond then
          Exit(False);
        SetFloatLane(I, SquareRoot(V), IsDouble);
      end;
    end;
  end;
  Finish;
  Result := True;
end;

function TSimd.AcrossLanes(W: Int64): Boolean;
begin
  var Op := Integer((W shr 12) and 31);
  if (Op = 12) or (Op = 15) then
  begin
    // FMAXNMV, FMINNMV, FMAXV, FMINV of 4 singles, by pairs
    if not FU or (FQuad = 0) or (FSize and 1 <> 0) then
      Exit(False);
    var Sign := 1;
    if FSize >= 2 then
      Sign := -1;
    var A := Extreme(FloatLane(FRn, 0, False), FloatLane(FRn, 1, False), Sign, Op = 12);
    var B := Extreme(FloatLane(FRn, 2, False), FloatLane(FRn, 3, False), Sign, Op = 12);
    SetFloatLane(0, Extreme(A, B, Sign, Op = 12), False);
    FQuad := 0;
    Finish;
    Exit(True);
  end;
  if not (Op in [3, 10, 26, 27]) or (FSize = 3) or (FLanes < 4) or ((Op = 27) and FU) then
    Exit(False);
  var R := Element(FRn, FSize, 0);
  for var I := 1 to FLanes - 1 do
  begin
    var V := Element(FRn, FSize, I);
    if (Op = 3) or (Op = 27) then
      R := R + V
    else if (V > R) = (Op = 10) then
      R := V;
  end;
  if Op = 3 then
    SetLane(FSize + 1, 0, R)
  else
    SetLane(FSize, 0, R);
  FQuad := 0;
  Finish;
  Result := True;
end;

// Scalars from the two lanes of a register: FADDP and the maximum and minimum
function TSimd.Pairwise(W: Int64): Boolean;
begin
  var Op := Integer((W shr 12) and 31);
  if not FU or not (Op in [12, 13, 15]) or ((Op = 13) and (FSize >= 2)) then
    Exit(False);
  var IsDouble := (FSize and 1) <> 0;
  var A := FloatLane(FRn, 0, IsDouble);
  var B := FloatLane(FRn, 1, IsDouble);
  var Sign := 1;
  if FSize >= 2 then
    Sign := -1;
  if Op = 13 then
    A := Arithmetic(2, A, B)
  else
    A := Extreme(A, B, Sign, Op = 12);
  SetFloatLane(0, A, IsDouble);
  Finish;
  Result := True;
end;

{ Shifts by a number in the instruction }

function TSimd.ShiftImmediate(W: Int64): Boolean;
begin
  var Imm := Integer((W shr 16) and 127);
  var Op := Integer((W shr 11) and 31);
  FSize := 3;
  while (Imm shr (FSize + 3)) = 0 do
    Dec(FSize);
  var Bits := 8 shl FSize;
  var Right := Bits * 2 - Imm;
  var Left := Imm - Bits;
  if Op in [16, 17, 18, 19] then
  begin
    // To half the width: SHRN, RSHRN, SQSHRUN, SQRSHRUN; SQSHRN, SQRSHRN, UQSHRN, UQRSHRN
    if (FSize = 3) or (FIsScalar and (Op <= 17) and not FU) then
      Exit(False);
    var Count := 8 shr FSize;
    if FIsScalar then
      Count := 1;
    if FQuad <> 0 then
      FLow := VLow[FRd];
    var IsUnsigned := (Op >= 18) and FU;
    for var I := 0 to Count - 1 do
    begin
      var V := Lane(FRn, FSize + 1, I);
      if not IsUnsigned then
        V := SignExtend(V, Bits * 2);
      V := ShiftLane(V, -Right, Bits * 2, IsUnsigned, Odd(Op), False);
      if (Op >= 18) or FU then
      begin
        if IsUnsigned and (V < 0) then
          V := Ones(Bits)
        else
          V := Saturate(V, Bits, FU);
      end;
      SetLane(FSize, FQuad * Count + I, V);
    end;
    Finish;
    Exit(True);
  end;
  if Op = 20 then
  begin
    // SSHLL, USHLL
    if FIsScalar or (FSize = 3) then
      Exit(False);
    var Count := 8 shr FSize;
    for var I := 0 to Count - 1 do
      SetLane(FSize + 1, I, Element(FRn, FSize, FQuad * Count + I) shl Left);
    FQuad := 1;
    Finish;
    Exit(True);
  end;
  if FIsScalar then
    FLanes := 1
  else
  begin
    if (FSize = 3) and (FQuad = 0) then
      Exit(False);
    FLanes := (8 shl FQuad) shr FSize;
  end;
  if (Op = 28) or (Op = 31) then
  begin
    // SCVTF, UCVTF, FCVTZS, FCVTZU with a fixed point
    if FSize < 2 then
      Exit(False);
    var IsDouble := FSize = 3;
    for var I := 0 to FLanes - 1 do
      if Op = 28 then
        SetLane(FSize, I, FromFixed(Element(FRn, FSize, I), not FU, Right, IsDouble))
      else
        SetLane(FSize, I, ToFixed(FloatLane(FRn, I, IsDouble), not FU, Bits, Right));
    Finish;
    Exit(True);
  end;
  var IsSaturating := (Op = 12) or (Op = 14);
  if not (Op in [0, 2, 4, 6, 8, 10, 12, 14]) or ((Op in [8, 12]) and not FU) then
    Exit(False);
  if FIsScalar and (FSize < 3) and not IsSaturating then
    Exit(False);
  for var I := 0 to FLanes - 1 do
  begin
    var V := Element(FRn, FSize, I);
    var D := Lane(FRd, FSize, I);
    var R: Int64 := 0;
    case Op of
      0, 2, 4, 6:
      begin
        // SSHR, SSRA, SRSHR, SRSRA and those without a sign
        R := ShiftLane(V, -Right, Bits, FU, Op >= 4, False);
        if Op and 2 <> 0 then
          R := R + D;
      end;
      8:
        // SRI
        if Right = 64 then
          R := D
        else
          R := (V shr Right) or (D and not (Ones(Bits) shr Right));
      10:
      begin
        // SHL, SLI
        R := V shl Left;
        if FU then
          R := R or (D and Ones(Left));
      end;
      12:
      begin
        // SQSHLU: from a number with a sign to one without
        V := SignExtend(V, Bits);
        if V > 0 then
          R := ShiftLane(V, Left, Bits, True, False, True);
      end;
      14:
        R := ShiftLane(V, Left, Bits, FU, False, True);
    end;
    SetLane(FSize, I, R);
  end;
  Finish;
  Result := True;
end;

{ One lane of Vm with all lanes }

function TSimd.ByElement(W: Int64): Boolean;
begin
  var Op := Integer((W shr 12) and 15);
  var High := Integer((W shr 11) and 1);
  var Low := Integer((W shr 21) and 1);
  var Middle := Integer((W shr 20) and 1);
  if (Op = 1) or (Op = 5) or (Op = 9) then
  begin
    // FMLA, FMLS, FMUL, FMULX
    if (FSize < 2) or (FU and (Op <> 9)) then
      Exit(False);
    var IsDouble := FSize = 3;
    var Index := High * 2 + Low;
    if IsDouble then
    begin
      if (Low <> 0) or (not FIsScalar and (FQuad = 0)) then
        Exit(False);
      Index := High;
    end;
    if not FIsScalar then
      FLanes := (2 shl FQuad) shr Ord(IsDouble);
    var B := FloatLane(FRm, Index, IsDouble);
    for var I := 0 to FLanes - 1 do
    begin
      var A := FloatLane(FRn, I, IsDouble);
      if Op = 9 then
      begin
        if FU then
          SetFloatLane(I, MultiplyExtended(A, B), IsDouble)
        else
          SetFloatLane(I, Arithmetic(0, A, B), IsDouble);
      end
      else
      begin
        if Op = 5 then
          A := A xor TopBit;
        SetLane(FSize, I, MultiplyAdd(FloatLane(FRd, I, IsDouble), A, B, IsDouble));
      end;
    end;
    Finish;
    Exit(True);
  end;
  if (FSize = 0) or (FSize = 3) then
    Exit(False);
  var Rm := FRm;
  var Index := High * 2 + Low;
  if FSize = 1 then
  begin
    Index := Index * 2 + Middle;
    Rm := Rm and 15;
  end;
  var Bits := 8 shl FSize;
  var IsLong := Op in [2, 3, 6, 7, 10, 11];
  if (Op in [0, 4]) and not FU or (Op in [3, 7, 8, 11, 12, 13]) and FU or (Op >= 14) then
    Exit(False);
  if FIsScalar and not (Op in [3, 7, 11, 12, 13]) then
    Exit(False);
  if IsLong then
  begin
    var Count := 8 shr FSize;
    if FIsScalar then
      Count := 1;
    var B := Element(Rm, FSize, Index);
    for var I := 0 to Count - 1 do
    begin
      var A := Element(FRn, FSize, FQuad * Count + I);
      var D := Lane(FRd, FSize + 1, I);
      var R: Int64 := 0;
      case Op of
        2:
          R := D + A * B;
        6:
          R := D - A * B;
        10:
          R := A * B;
        11:
          R := DoublingLong(A, B, Bits);
        3, 7:
          R := AddWithSaturation(
            SignExtend(D, Bits * 2),
            DoublingLong(A, B, Bits),
            Op = 7,
            Bits * 2
          );
      end;
      SetLane(FSize + 1, I, R);
    end;
    if not FIsScalar then
      FQuad := 1;
    Finish;
    Exit(True);
  end;
  var B := SignedLane(Rm, FSize, Index);
  for var I := 0 to FLanes - 1 do
  begin
    var A := SignedLane(FRn, FSize, I);
    var R: Int64;
    if Op = 0 then
      R := Lane(FRd, FSize, I) + A * B
    else if Op = 4 then
      R := Lane(FRd, FSize, I) - A * B
    else if Op = 8 then
      R := A * B
    else
      R := DoublingHigh(A, B, Bits, Op = 13);
    SetLane(FSize, I, R);
  end;
  Finish;
  Result := True;
end;

{ Moving lanes }

function TSimd.Permute(W: Int64): Boolean;
begin
  if (FSize = 3) and (FQuad = 0) then
    Exit(False);
  var Op := Integer((W shr 12) and 7);
  var Half := FLanes div 2;
  // The second of each kind takes the odd lanes or the upper half
  var Second := Op shr 2;
  for var I := 0 to Half - 1 do
    case Op and 3 of
      1:
      begin
        SetLane(FSize, I, Lane(FRn, FSize, I * 2 + Second)); // UZP
        SetLane(FSize, Half + I, Lane(FRm, FSize, I * 2 + Second));
      end;
      2:
      begin
        SetLane(FSize, I * 2, Lane(FRn, FSize, I * 2 + Second)); // TRN
        SetLane(FSize, I * 2 + 1, Lane(FRm, FSize, I * 2 + Second));
      end;
      3:
      begin
        SetLane(FSize, I * 2, Lane(FRn, FSize, Second * Half + I)); // ZIP
        SetLane(FSize, I * 2 + 1, Lane(FRm, FSize, Second * Half + I));
      end;
    else
      Exit(False);
    end;
  Finish;
  Result := True;
end;

// TBX; TBL is in Arm.Cpu
function TSimd.Lookup(W: Int64): Boolean;
begin
  if (W and $1000) = 0 then
    Exit(False);
  var Limit := (Integer((W shr 13) and 3) + 1) * 16;
  FLow := VLow[FRd];
  FHigh := VHigh[FRd];
  for var I := 0 to (8 shl FQuad) - 1 do
  begin
    var At := Integer(Lane(FRm, 0, I));
    if At < Limit then
      SetLane(0, I, Lane((FRn + At div 16) and 31, 0, At and 15));
  end;
  Finish;
  Result := True;
end;

// SMOV
function TSimd.SignedMove(W: Int64): Boolean;
begin
  var Size := 0;
  while (Size < 3) and (((FRm shr Size) and 1) = 0) do
    Inc(Size);
  if (Size = 3) or ((Size = 2) and (FQuad = 0)) then
    Exit(False);
  var V := SignedLane(FRn, Size, FRm shr (Size + 1));
  if FQuad = 0 then
    V := V and Low32;
  if FRd <> 31 then
    X[FRd] := V;
  Result := True;
end;

// The bits of a double from the 8 bits of an instruction: a sign, 3 bits of exponent, 4 of fraction
function ShortFloat(Imm: Int64): Int64;
begin
  Result := ((Imm shr 7) shl 63) or ((Imm and $3F) shl 48);
  if (Imm and $40) <> 0 then
    Result := Result or $3FC0000000000000
  else
    Result := Result or $4000000000000000;
end;

// FMOV of a number to all lanes
function TSimd.FloatImmediate(W: Int64): Boolean;
begin
  if FIsScalar or ((W and $F800) <> $F000) or (FU and (FQuad = 0)) then
    Exit(False);
  var V := ShortFloat(((W shr 5) and 31) or ((W shr 11) and $E0));
  if not FU then
  begin
    V := Narrow(V);
    V := V or (V shl 32);
  end;
  FLow := V;
  FHigh := V;
  Finish;
  Result := True;
end;

{ Scalars }

function TSimd.ScalarFloat(W: Int64): Boolean;
begin
  if (W and $20000000) <> 0 then
    Exit(False);
  if ((W and $200000) = 0) or ((W and $FC00) = 0) then
    Exit(ToAndFromGeneral(W));
  if ((W and $80000000) <> 0) or (FSize >= 2) then
    Exit(False);
  var IsDouble := FSize = 1;
  FQuad := 0;
  var A := FloatLane(FRn, 0, IsDouble);
  if (W and $1FFC00) = $07C000 then
    A := RoundBits(A, 0) // FRINTI
  else if (W and $C00) = $800 then
  begin
    var B := FloatLane(FRm, 0, IsDouble);
    case Integer((W shr 12) and 15) of
      4:
        A := Extreme(A, B, 1, False);
      5:
        A := Extreme(A, B, -1, False);
      6:
        A := Extreme(A, B, 1, True);
      7:
        A := Extreme(A, B, -1, True);
      8:
        A := Arithmetic(0, A, B) xor TopBit; // FNMUL
    else
      Exit(False);
    end;
  end
  else
    Exit(False);
  SetFloatLane(0, A, IsDouble);
  Finish;
  Result := True;
end;

// The conversions between floating point registers and general ones, with a fixed point too
function TSimd.ToAndFromGeneral(W: Int64): Boolean;
begin
  var Wide := (W and $80000000) <> 0;
  var Bits := 32;
  if Wide then
    Bits := 64;
  var Op := Integer((W shr 16) and 7);
  var Mode := Integer((W shr 19) and 3);
  FQuad := 0;
  if (FSize = 2) and Wide and ((W and $3FFC00) = $2E0000) then
  begin
    if FRd <> 31 then
      X[FRd] := VHigh[FRn]; // FMOV from the upper half
    Exit(True);
  end;
  if (FSize = 2) and Wide and ((W and $3FFC00) = $2F0000) then
  begin
    VHigh[FRd] := X[FRn];
    Exit(True);
  end;
  if FSize >= 2 then
    Exit(False);
  var IsDouble := FSize = 1;
  var Fraction := 0;
  if (W and $200000) = 0 then
  begin
    Fraction := 64 - Integer((W shr 10) and 63);
    if (Fraction > Bits) or not (((Mode = 3) and (Op <= 1)) or ((Mode = 0) and (Op in [2, 3]))) then
      Exit(False);
  end;
  if (Op = 2) or (Op = 3) then
  begin
    if Mode <> 0 then
      Exit(False);
    var V := X[FRn] and Ones(Bits);
    if Op = 2 then
      V := SignExtend(V, Bits);
    SetLane(2 + FSize, 0, FromFixed(V, Op = 2, Fraction, IsDouble));
    Finish;
    Exit(True);
  end;
  if (Op >= 6) or ((Op >= 4) and (Mode <> 0)) then
    Exit(False);
  if Op >= 4 then
    Mode := 4;
  var V := FloatLane(FRn, 0, IsDouble);
  if Mode <> 3 then
    V := RoundBits(V, Mode);
  V := ToFixed(V, (Op and 1) = 0, Bits, Fraction) and Ones(Bits);
  if FRd <> 31 then
    X[FRd] := V;
  Result := True;
end;

// FMADD, FMSUB, FNMADD, FNMSUB
function TSimd.MultiplyAddScalar(W: Int64): Boolean;
begin
  if FSize >= 2 then
    Exit(False);
  var IsDouble := FSize = 1;
  FQuad := 0;
  var A := FloatLane(Integer((W shr 10) and 31), 0, IsDouble);
  var N := FloatLane(FRn, 0, IsDouble);
  var IsNegated := (W and $200000) <> 0;
  var IsMinus := (W and $8000) <> 0;
  if IsNegated then
    A := A xor TopBit;
  if IsMinus <> IsNegated then
    N := N xor TopBit;
  SetLane(2 + FSize, 0, MultiplyAdd(A, N, FloatLane(FRm, 0, IsDouble), IsDouble));
  Finish;
  Result := True;
end;

end.
