unit Arm.Floats;

// The arithmetic of the floating point instructions, on the bits of doubles: what the operations
// of Puy leave open (NaNs, rounding to a single, a product and a sum in one rounding) is done here
// as the Arm Architecture Reference Manual says. Rounding is to nearest, even (FPCR is not used).

{$R-}
{$Q-}

interface

const
  Low32 = $FFFFFFFF;
  TopBit = Int64(-9223372036854775808);
  QuietBit = $8000000000000;
  Infinity_ = $7FF0000000000000;
  DefaultNan = $7FF8000000000000;
  Magnitude = $7FFFFFFFFFFFFFFF;

// The lowest Count bits
function Ones(Count: Integer): Int64;
function SignExtend(Value: Int64; Bits: Integer): Int64;
// The zeros above the highest one of the lowest Bits bits
function CountLeadingZeros(Value: Int64; Bits: Integer): Integer;

function IsNanBits(Bits: Int64): Boolean;
function ToDouble(Bits: Int64): Double;
function FromDouble(const Value: Double): Int64;
// The bits of a single as those of a double (exact; a NaN keeps its payload and does not get quiet)
function Widen(Bits: Int64): Int64;
// The bits of a double as those of a single, rounded
function Narrow(Bits: Int64): Int64;
// The NaN that an operation on A and B gives, if one of them is a NaN
function PickNan(A, B: Int64; out Nan: Int64): Boolean;
// Op: 0 FMUL, 1 FDIV, 2 FADD, 3 FSUB
function Arithmetic(Op: Integer; A, B: Int64): Int64;
function SquareRoot(A: Int64): Int64;
// The larger one (Sign = 1) or the smaller one (Sign = -1); IsNumber: a quiet NaN gives way
function Extreme(A, B: Int64; Sign: Integer; IsNumber: Boolean): Int64;
// A + N * M, rounded once: to a double, or to a single, whose bits are the result then
function MultiplyAdd(A, N, M: Int64; IsDouble: Boolean): Int64;
// Round to an integral number. Mode: 0 to nearest, even; 1 up; 2 down; 3 to zero; 4 to nearest, away
function RoundBits(Bits: Int64; Mode: Integer): Int64;
// To an integer of Size bits: to zero, and to the nearest number that there is
function ToInteger(Bits: Int64; IsSigned: Boolean; Size: Integer): Int64;
// The same for the number times 2 to the power of Fraction
function ToFixed(Bits: Int64; IsSigned: Boolean; Size, Fraction: Integer): Int64;
// An integer divided by 2 to the power of Fraction, rounded once: the bits of a double or a single
function FromFixed(Value: Int64; IsSigned: Boolean; Fraction: Integer; IsDouble: Boolean): Int64;

implementation

function Ones(Count: Integer): Int64;
begin
  if Count >= 64 then
    Exit(-1);
  Result := (Int64(1) shl Count) - 1;
end;

function SignExtend(Value: Int64; Bits: Integer): Int64;
begin
  if Bits >= 64 then
    Exit(Value);
  if (Value shr (Bits - 1)) and 1 <> 0 then
    Exit(Value or not Ones(Bits));
  Result := Value and Ones(Bits);
end;

function CountLeadingZeros(Value: Int64; Bits: Integer): Integer;
begin
  // A bit behind the lowest one ends the count
  if Bits < 64 then
    Value := (Value shl (64 - Bits)) or (Int64(1) shl (63 - Bits));
  if Value = 0 then
    Exit(64);
  Result := 0;
  var Step := 32;
  while Step > 0 do
  begin
    if Value shr (64 - Step) = 0 then
    begin
      Result := Result + Step;
      Value := Value shl Step;
    end;
    Step := Step shr 1;
  end;
end;

function IsNanBits(Bits: Int64): Boolean;
begin
  Result := (Bits and Magnitude) > Infinity_;
end;

function ToDouble(Bits: Int64): Double;
begin
  Result := Double.FromBits(UInt64(Bits));
end;

function FromDouble(const Value: Double): Int64;
begin
  Result := Int64(Value.ToBits);
end;

function Widen(Bits: Int64): Int64;
begin
  Bits := Bits and Low32;
  var Sign := (Bits shr 31) shl 63;
  var Exponent := (Bits shr 23) and 255;
  var Fraction := Bits and $7FFFFF;
  if Exponent = 255 then
    Exit(Sign or Infinity_ or (Fraction shl 29));
  if Exponent = 0 then
  begin
    if Fraction = 0 then
      Exit(Sign);
    // Subnormal: 2^-149 times the fraction
    var Shift := CountLeadingZeros(Fraction, 24);
    Exponent := 1 - Shift;
    Fraction := (Fraction shl Shift) and $7FFFFF;
  end;
  Result := Sign or ((Exponent + 896) shl 52) or (Fraction shl 29);
end;

// The number Mantissa * 2^(Exponent - 63), whose highest bit is 1; IsSticky: and a little more
function Round(Sign, Mantissa: Int64; Exponent: Integer; IsSticky, IsDouble: Boolean): Int64;
begin
  var FractionBits := 23;
  var Bias := 127;
  Sign := Sign shl 31;
  if IsDouble then
  begin
    FractionBits := 52;
    Bias := 1023;
    Sign := Sign shl 32;
  end;
  var Field := Exponent + Bias;
  if Field > Bias * 2 then
    Exit(Sign or (Int64(Bias * 2 + 1) shl FractionBits));
  var Shift := 63 - FractionBits;
  if Field <= 0 then
  begin
    // Subnormal
    Shift := Shift + 1 - Field;
    Field := 1;
  end;
  if Shift > 64 then
    Exit(Sign);
  var Value: Int64 := 0;
  var Rest := Mantissa;
  if Shift < 64 then
  begin
    Value := Mantissa shr Shift;
    Rest := Mantissa shl (64 - Shift);
  end;
  // The highest bit of Rest is half a unit
  if (Rest < 0) and (((Rest and Magnitude) <> 0) or IsSticky or (Value and 1 <> 0)) then
    Inc(Value);
  // The leading one counts as a part of the exponent; the round up may carry, up to infinity
  Result := Sign or ((Int64(Field - 1) shl FractionBits) + Value);
end;

function Narrow(Bits: Int64): Int64;
begin
  var Exponent := Integer((Bits shr 52) and 2047);
  var Fraction := Bits and $FFFFFFFFFFFFF;
  var Sign := Bits shr 63;
  if Exponent = 2047 then
    Exit((Sign shl 31) or $7F800000 or (Fraction shr 29));
  if Exponent = 0 then
    Exit(Sign shl 31); // far below what a single can hold
  Result := Round(Sign, (Fraction shl 11) or TopBit, Exponent - 1023, False, False);
end;

function PickNan(A, B: Int64; out Nan: Int64): Boolean;
begin
  Nan := 0;
  if IsNanBits(A) and ((A and QuietBit) = 0) then
    Nan := A or QuietBit
  else if IsNanBits(B) and ((B and QuietBit) = 0) then
    Nan := B or QuietBit
  else if IsNanBits(A) then
    Nan := A
  else if IsNanBits(B) then
    Nan := B
  else
    Exit(False);
  Result := True;
end;

function Arithmetic(Op: Integer; A, B: Int64): Int64;
begin
  if PickNan(A, B, Result) then
    Exit;
  var A1 := A and Magnitude;
  var B1 := B and Magnitude;
  var Sign := (A xor B) and TopBit;
  if Op = 1 then
  begin
    if ((A1 = 0) and (B1 = 0)) or ((A1 = Infinity_) and (B1 = Infinity_)) then
      Exit(DefaultNan);
    if (A1 = Infinity_) or (B1 = 0) then
      Exit(Sign or Infinity_);
    Exit(FromDouble(ToDouble(A) / ToDouble(B)));
  end;
  if Op = 0 then
  begin
    if ((A1 = 0) and (B1 = Infinity_)) or ((A1 = Infinity_) and (B1 = 0)) then
      Exit(DefaultNan);
    Exit(FromDouble(ToDouble(A) * ToDouble(B)));
  end;
  if Op = 3 then
    B := B xor TopBit;
  if (A1 = Infinity_) and (B1 = Infinity_) and (A <> B) then
    Exit(DefaultNan);
  Result := FromDouble(ToDouble(A) + ToDouble(B));
end;

function SquareRoot(A: Int64): Int64;
begin
  if IsNanBits(A) then
    Exit(A or QuietBit);
  if (A = TopBit) or (A = Infinity_) then
    Exit(A);
  if A < 0 then
    Exit(DefaultNan);
  Result := FromDouble(Sqrt(ToDouble(A)));
end;

function Extreme(A, B: Int64; Sign: Integer; IsNumber: Boolean): Int64;
begin
  if IsNumber then
  begin
    var AIsQuiet := IsNanBits(A) and (A and QuietBit <> 0);
    var BIsQuiet := IsNanBits(B) and (B and QuietBit <> 0);
    if AIsQuiet and not IsNanBits(B) then
      Exit(B);
    if BIsQuiet and not IsNanBits(A) then
      Exit(A);
  end;
  if PickNan(A, B, Result) then
    Exit;
  // As integers the magnitudes are in order, and -0 is below 0
  var X := A;
  if X < 0 then
    X := TopBit - X - 1;
  var Y := B;
  if Y < 0 then
    Y := TopBit - Y - 1;
  if (X > Y) = (Sign > 0) then
    Result := A
  else
    Result := B;
end;

// A number that is not 0, as Mantissa * 2^Exponent with 53 bits in the mantissa
procedure Split(Bits: Int64; out Mantissa: Int64; out Exponent: Integer);
begin
  Mantissa := Bits and $FFFFFFFFFFFFF;
  Exponent := Integer((Bits shr 52) and 2047);
  if Exponent = 0 then
  begin
    var Shift := CountLeadingZeros(Mantissa, 53);
    Mantissa := Mantissa shl Shift;
    Exponent := 1 - Shift;
  end
  else
    Mantissa := Mantissa or $10000000000000;
  Exponent := Exponent - 1075;
end;

function MultiplyAdd(A, N, M: Int64; IsDouble: Boolean): Int64;
begin
  var IsUndefined := (((N and Magnitude) = Infinity_) and ((M and Magnitude) = 0)) or
      (((M and Magnitude) = Infinity_) and ((N and Magnitude) = 0));
  var ProductSign := (N xor M) and TopBit;
  var Special: Int64 := 0;
  var IsSpecial := True;
  var AIsQuiet := IsNanBits(A) and (A and QuietBit <> 0);
  if IsUndefined and AIsQuiet then
    Special := DefaultNan
  else if IsNanBits(A) and not AIsQuiet then
    Special := A or QuietBit
  else if IsNanBits(N) and (N and QuietBit = 0) then
    Special := N or QuietBit
  else if IsNanBits(M) and (M and QuietBit = 0) then
    Special := M or QuietBit
  else if AIsQuiet then
    Special := A
  else if IsNanBits(N) then
    Special := N
  else if IsNanBits(M) then
    Special := M
  else if IsUndefined then
    Special := DefaultNan
  else if ((N and Magnitude) = Infinity_) or ((M and Magnitude) = Infinity_) then
  begin
    Special := ProductSign or Infinity_;
    if (A and Magnitude = Infinity_) and (A <> Special) then
      Special := DefaultNan;
  end
  else if A and Magnitude = Infinity_ then
    Special := A
  else if ((N and Magnitude) = 0) or ((M and Magnitude) = 0) then
  begin
    // The product is 0
    if A and Magnitude <> 0 then
      Special := A
    else if A = ProductSign then
      Special := A
    else
      Special := 0;
  end
  else
    IsSpecial := False;
  if IsSpecial then
  begin
    if IsDouble then
      Exit(Special);
    Exit(Narrow(Special));
  end;

  // The product: 106 bits, moved up so that the highest one is bit 125 of High and Low
  var MantissaN, MantissaM: Int64;
  var ExponentN, ExponentM: Integer;
  Split(N, MantissaN, ExponentN);
  Split(M, MantissaM, ExponentM);
  var Exponent := ExponentN + ExponentM;
  var High := Int64(UInt64.MultiplyHigh(UInt64(MantissaN), UInt64(MantissaM)));
  var Low := MantissaN * MantissaM;
  var Up := CountLeadingZeros(High, 64) - 2;
  High := (High shl Up) or (Low shr (64 - Up));
  Low := Low shl Up;
  Exponent := Exponent - Up;
  var Sign := ProductSign;
  var IsSticky := False;
  if A and Magnitude <> 0 then
  begin
    var OtherHigh, OtherLow: Int64;
    var OtherExponent: Integer;
    Split(A, OtherHigh, OtherExponent);
    // Bit 52 goes to bit 125
    OtherHigh := OtherHigh shl 9;
    OtherLow := 0;
    OtherExponent := OtherExponent - 73;
    var OtherSign := A and TopBit;
    // The larger one first
    if (OtherExponent > Exponent) or
        ((OtherExponent = Exponent) and
        (OtherHigh > High)) then
    begin
      var T := High;
      High := OtherHigh;
      OtherHigh := T;
      T := Low;
      Low := OtherLow;
      OtherLow := T;
      T := Sign;
      Sign := OtherSign;
      OtherSign := T;
      var E := Exponent;
      Exponent := OtherExponent;
      OtherExponent := E;
    end;
    // The other one down to the same exponent
    var Down := Exponent - OtherExponent;
    if Down >= 128 then
    begin
      IsSticky := True;
      OtherHigh := 0;
      OtherLow := 0;
    end
    else
    begin
      if Down >= 64 then
      begin
        IsSticky := OtherLow <> 0;
        OtherLow := OtherHigh;
        OtherHigh := 0;
        Down := Down - 64;
      end;
      if Down > 0 then
      begin
        IsSticky := IsSticky or (OtherLow shl (64 - Down) <> 0);
        OtherLow := (OtherLow shr Down) or (OtherHigh shl (64 - Down));
        OtherHigh := OtherHigh shr Down;
      end;
    end;
    if OtherSign = Sign then
    begin
      Low := Low + OtherLow;
      High := High + OtherHigh;
      if UInt64(Low) < UInt64(OtherLow) then
        Inc(High);
    end
    else
    begin
      // What was cut off belongs to the number that is taken away
      if IsSticky then
      begin
        Inc(OtherLow);
        if OtherLow = 0 then
          Inc(OtherHigh);
      end;
      var Before := Low;
      Low := Low - OtherLow;
      High := High - OtherHigh;
      if UInt64(Before) < UInt64(OtherLow) then
        Dec(High);
      if (High or Low) = 0 then
        Exit(0);
    end;
  end;
  // The highest one to bit 127
  if High = 0 then
  begin
    High := Low;
    Low := 0;
    Exponent := Exponent - 64;
  end;
  Up := CountLeadingZeros(High, 64);
  if Up > 0 then
  begin
    High := (High shl Up) or (Low shr (64 - Up));
    Low := Low shl Up;
  end;
  Result := Round(Sign shr 63, High, Exponent - Up + 127, IsSticky or (Low <> 0), IsDouble);
end;

function RoundBits(Bits: Int64; Mode: Integer): Int64;
begin
  if IsNanBits(Bits) then
    Exit(Bits or QuietBit);
  var Exponent := Integer((Bits shr 52) and 2047) - 1023;
  if Exponent >= 52 then
    Exit(Bits);
  var Sign := Bits and TopBit;
  var Value := Bits and Magnitude;
  if Value = 0 then
    Exit(Bits);
  var Up := ((Mode = 1) and (Sign = 0)) or ((Mode = 2) and (Sign <> 0));
  if Exponent < 0 then
  begin
    // Below 1: the result is 0 or 1
    var Half := $3FE0000000000000;
    if Up or ((Mode = 0) and (Value > Half)) or ((Mode = 4) and (Value >= Half)) then
      Exit(Sign or $3FF0000000000000);
    Exit(Sign);
  end;
  var Unit_ := Int64(1) shl (52 - Exponent);
  var Rest := Value and (Unit_ - 1);
  Value := Value - Rest;
  if Rest <> 0 then
  begin
    var Double_ := Rest * 2;
    var IsOdd := (Value and Unit_) <> 0;
    if Exponent = 0 then
      IsOdd := True; // the one is not in the fraction
    if Up or ((Mode = 4) and (Double_ >= Unit_)) or
        ((Mode = 0) and ((Double_ > Unit_) or ((Double_ = Unit_) and IsOdd))) then
      Value := Value + Unit_;
  end;
  Result := Sign or Value;
end;

function ToInteger(Bits: Int64; IsSigned: Boolean; Size: Integer): Int64;
begin
  if IsNanBits(Bits) then
    Exit(0);
  var Exponent := Integer((Bits shr 52) and 2047) - 1023;
  if Exponent < 0 then
    Exit(0);
  var IsNegative := Bits < 0;
  if IsNegative and not IsSigned then
    Exit(0);
  var Limit := Size;
  if IsSigned then
    Dec(Limit);
  if Exponent >= Limit then
  begin
    if IsNegative then
      Exit(Int64(-1) shl Limit);
    Exit(Ones(Limit));
  end;
  Result := (Bits and $FFFFFFFFFFFFF) or $10000000000000;
  if Exponent >= 52 then
    Result := Result shl (Exponent - 52)
  else
    Result := Result shr (52 - Exponent);
  if IsNegative then
    Result := -Result;
end;

function ToFixed(Bits: Int64; IsSigned: Boolean; Size, Fraction: Integer): Int64;
begin
  var Exponent := Integer((Bits shr 52) and 2047);
  if (Exponent <> 0) and (Exponent <> 2047) then
  begin
    Exponent := Exponent + Fraction;
    if Exponent > 2046 then
      Exponent := 2046;
    Bits := (Bits and not Infinity_) or (Int64(Exponent) shl 52);
  end;
  Result := ToInteger(Bits, IsSigned, Size);
end;

function FromFixed(Value: Int64; IsSigned: Boolean; Fraction: Integer; IsDouble: Boolean): Int64;
begin
  if Value = 0 then
    Exit(0);
  var Sign: Int64 := 0;
  if IsSigned and (Value < 0) then
  begin
    Sign := 1;
    Value := -Value;
  end;
  var Up := CountLeadingZeros(Value, 64);
  Result := Round(Sign, Value shl Up, 63 - Up - Fraction, False, IsDouble);
end;

end.
