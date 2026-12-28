unit Greetings;

interface

function Greeting(const Name: string): string;

implementation

function Greeting(const Name: string): string;
begin
  if Name = '' then
    Result := 'Hello from Puy!'
  else
    Result := 'Hello, ' + Name + '!';
end;

end.
