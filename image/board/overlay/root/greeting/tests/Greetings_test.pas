unit Greetings_test;

interface

implementation

uses
  Greetings,
  Puy.Testing;

[Test]
procedure GreetsByName;
begin
  Assert(Greeting('Puy') = 'Hello, Puy!');
end;

end.
