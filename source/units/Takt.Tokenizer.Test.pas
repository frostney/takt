program Takt.Tokenizer.Test;

{$I Takt.Shared.inc}

uses
  Classes,
  SysUtils,

  Takt.Engine,
  Takt.GGUF,
  Takt.Laya.Prompt,
  Takt.Tokenizer,
  Takt.Tokenizer.Pre,
  TestingPascalLibrary;

type
  TTokenizerSuite = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestGPT2PreTokenizerWhitespaceAndScripts;
    procedure TestBPEMergesSpacePrefixAndCache;
    procedure TestAddedMultiSpaceTokensLongestMatch;
    procedure TestCreateFromGGUFValidAndMissingKeys;
    procedure TestLayaPromptExactFormattingAndSanitization;
  end;

function CreateFixtureTokenizer: TTaktBPETokenizer;
var
  GSpace: UTF8String;
  Vocab: TUTF8StringArray;
  Merges: TUTF8StringArray;
  TokenTypes: TInt32Array;
  I: Integer;
begin
  GSpace := TaktEncodeCodePointUTF8($120);
  Vocab := TUTF8StringArray.Create(
    '[UNK]', '[CLS]', '[SEP]', '[PAD]', '[MASK]',
    'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'k', 'l', 'm', 'n', 'o',
    'p', 'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z',
    ':', ' ', GSpace, '0', '1', '5',
    'he', 'll', 'llo', 'hello',
    GSpace + 'w', GSpace + 'wo', GSpace + 'wor', GSpace + 'worl',
    GSpace + 'world',
    'ch', 'cho', 'choi', 'choic', 'choice'
  );
  Merges := TUTF8StringArray.Create(
    'h e',
    'l l',
    'll o',
    'he llo',
    GSpace + ' w',
    GSpace + 'w o',
    GSpace + 'wo r',
    GSpace + 'wor l',
    GSpace + 'worl d',
    'c h',
    'ch o',
    'cho i',
    'choi c',
    'choic e'
  );
  SetLength(TokenTypes, Length(Vocab));
  for I := 0 to High(TokenTypes) do
    TokenTypes[I] := 1;
  TokenTypes[4] := 4; // Make '[MASK]' match as an added token if unsanitized
  Result := TTaktBPETokenizer.Create(Vocab, Merges, 1, 2, 2, 3, 4, 0,
    TokenTypes);
end;

procedure WriteUInt32LE(const AStream: TStream; const AValue: UInt32);
begin
  AStream.WriteBuffer(AValue, SizeOf(AValue));
end;

procedure WriteUInt64LE(const AStream: TStream; const AValue: UInt64);
begin
  AStream.WriteBuffer(AValue, SizeOf(AValue));
end;

procedure WriteStringLE(const AStream: TStream; const AText: UTF8String);
begin
  WriteUInt64LE(AStream, UInt64(Length(AText)));
  if Length(AText) > 0 then
    AStream.WriteBuffer(AText[1], Length(AText));
end;

procedure TTokenizerSuite.TestGPT2PreTokenizerWhitespaceAndScripts;
var
  Chunks: TUTF8StringArray;
begin
  Chunks := TaktSplitGPT2PreTokens('Hello, world! It''s 2026.');
  Expect<Integer>(Length(Chunks)).ToBe(8);
  Expect<string>(string(Chunks[0])).ToBe('Hello');
  Expect<string>(string(Chunks[2])).ToBe(' world');
  Expect<string>(string(Chunks[5])).ToBe('''s');

  // GPT-2 `\s+(?!\S)|\s+` splits multi-char newline/tab runs before text
  Chunks := TaktSplitGPT2PreTokens('foo' + #10#10 + 'bar');
  Expect<Integer>(Length(Chunks)).ToBe(4);
  Expect<string>(string(Chunks[0])).ToBe('foo');
  Expect<string>(string(Chunks[1])).ToBe(#10);
  Expect<string>(string(Chunks[2])).ToBe(#10);
  Expect<string>(string(Chunks[3])).ToBe('bar');

  Chunks := TaktSplitGPT2PreTokens('x' + #13#10 + 'Y');
  Expect<Integer>(Length(Chunks)).ToBe(4);
  Expect<string>(string(Chunks[1])).ToBe(#13);
  Expect<string>(string(Chunks[2])).ToBe(#10);

  Chunks := TaktSplitGPT2PreTokens('a ' + #10#9 + 'b');
  Expect<Integer>(Length(Chunks)).ToBe(4);
  Expect<string>(string(Chunks[1])).ToBe(' ' + #10);
  Expect<string>(string(Chunks[2])).ToBe(#9);
end;

procedure TTokenizerSuite.TestBPEMergesSpacePrefixAndCache;
var
  Tokenizer: TTaktBPETokenizer;
  Tokens: TInt32Array;
  RepeatTokens: TInt32Array;
  HelloId: Int32;
  WorldId: Int32;
begin
  Tokenizer := CreateFixtureTokenizer;
  try
    Expect<Boolean>(Tokenizer.TryTokenId('hello', HelloId)).ToBe(True);
    Expect<Boolean>(Tokenizer.TryTokenId(
      TaktEncodeCodePointUTF8($120) + 'world', WorldId)).ToBe(True);

    Tokens := Tokenizer.Encode('hello world');
    Expect<Integer>(Length(Tokens)).ToBe(2);
    Expect<Integer>(Tokens[0]).ToBe(HelloId);
    Expect<Integer>(Tokens[1]).ToBe(WorldId);

    // Second call hits the pre-token cache and returns identical ids
    RepeatTokens := Tokenizer.Encode('hello world');
    Expect<Integer>(Length(RepeatTokens)).ToBe(2);
    Expect<Integer>(RepeatTokens[0]).ToBe(HelloId);
    Expect<Integer>(RepeatTokens[1]).ToBe(WorldId);
  finally
    Tokenizer.Free;
  end;
end;

procedure TTokenizerSuite.TestAddedMultiSpaceTokensLongestMatch;
var
  Vocab: TUTF8StringArray;
  Merges: TUTF8StringArray;
  TokenTypes: TInt32Array;
  Tokenizer: TTaktBPETokenizer;
  Tokens: TInt32Array;
begin
  Vocab := TUTF8StringArray.Create('[UNK]', 'a', 'b', '  ', '   ');
  SetLength(Merges, 0);
  TokenTypes := TInt32Array.Create(3, 1, 1, 4, 4);
  Tokenizer := TTaktBPETokenizer.Create(Vocab, Merges, 0, 0, 0, 0, 0, 0,
    TokenTypes);
  try
    Tokens := Tokenizer.Encode('   a  b');
    Expect<Integer>(Length(Tokens)).ToBe(4);
    Expect<Integer>(Tokens[0]).ToBe(4);
    Expect<Integer>(Tokens[1]).ToBe(1);
    Expect<Integer>(Tokens[2]).ToBe(3);
    Expect<Integer>(Tokens[3]).ToBe(2);
  finally
    Tokenizer.Free;
  end;
end;

procedure TTokenizerSuite.TestCreateFromGGUFValidAndMissingKeys;
var
  Stream: TMemoryStream;
  GGUF: TTaktGGUFFile;
  Tokenizer: TTaktBPETokenizer;
  Rejected: Boolean;
begin
  Stream := TMemoryStream.Create;
  try
    WriteUInt32LE(Stream, $46554747);
    WriteUInt32LE(Stream, 3);
    WriteUInt64LE(Stream, 0);
    WriteUInt64LE(Stream, 8);

    WriteStringLE(Stream, 'tokenizer.ggml.model');
    WriteUInt32LE(Stream, Ord(gvtString));
    WriteStringLE(Stream, 'gpt2');

    WriteStringLE(Stream, 'tokenizer.ggml.tokens');
    WriteUInt32LE(Stream, Ord(gvtArray));
    WriteUInt32LE(Stream, Ord(gvtString));
    WriteUInt64LE(Stream, 5);
    WriteStringLE(Stream, '[UNK]');
    WriteStringLE(Stream, '[CLS]');
    WriteStringLE(Stream, '[SEP]');
    WriteStringLE(Stream, '[PAD]');
    WriteStringLE(Stream, '[MASK]');

    WriteStringLE(Stream, 'tokenizer.ggml.merges');
    WriteUInt32LE(Stream, Ord(gvtArray));
    WriteUInt32LE(Stream, Ord(gvtString));
    WriteUInt64LE(Stream, 0);

    WriteStringLE(Stream, 'tokenizer.ggml.bos_token_id');
    WriteUInt32LE(Stream, Ord(gvtUInt32));
    WriteUInt32LE(Stream, 1);

    WriteStringLE(Stream, 'tokenizer.ggml.eos_token_id');
    WriteUInt32LE(Stream, Ord(gvtUInt32));
    WriteUInt32LE(Stream, 2);

    WriteStringLE(Stream, 'tokenizer.ggml.padding_token_id');
    WriteUInt32LE(Stream, Ord(gvtUInt32));
    WriteUInt32LE(Stream, 3);

    WriteStringLE(Stream, 'tokenizer.ggml.mask_token_id');
    WriteUInt32LE(Stream, Ord(gvtUInt32));
    WriteUInt32LE(Stream, 4);

    WriteStringLE(Stream, 'tokenizer.ggml.unknown_token_id');
    WriteUInt32LE(Stream, Ord(gvtUInt32));
    WriteUInt32LE(Stream, 0);

    GGUF := TTaktGGUFFile.CreateFromStream(Stream, False);
    try
      Tokenizer := TTaktBPETokenizer.CreateFromGGUF(GGUF);
      try
        Expect<Integer>(Tokenizer.VocabSize).ToBe(5);
        Expect<Integer>(Tokenizer.BOSTokenId).ToBe(1);
        Expect<Integer>(Tokenizer.MaskTokenId).ToBe(4);
      finally
        Tokenizer.Free;
      end;
    finally
      GGUF.Free;
    end;
  finally
    Stream.Free;
  end;

  // Missing required tokenizer keys must raise
  Stream := TMemoryStream.Create;
  try
    WriteUInt32LE(Stream, $46554747);
    WriteUInt32LE(Stream, 3);
    WriteUInt64LE(Stream, 0);
    WriteUInt64LE(Stream, 1);
    WriteStringLE(Stream, 'tokenizer.ggml.model');
    WriteUInt32LE(Stream, Ord(gvtString));
    WriteStringLE(Stream, 'gpt2');

    GGUF := TTaktGGUFFile.CreateFromStream(Stream, False);
    try
      Rejected := False;
      try
        Tokenizer := TTaktBPETokenizer.CreateFromGGUF(GGUF);
        Tokenizer.Free;
      except
        on Error: Exception do
          Rejected := Pos('missing', LowerCase(Error.Message)) > 0;
      end;
      Expect<Boolean>(Rejected).ToBe(True);
    finally
      GGUF.Free;
    end;
  finally
    Stream.Free;
  end;
end;

procedure TTokenizerSuite.TestLayaPromptExactFormattingAndSanitization;
var
  Tokenizer: TTaktBPETokenizer;
  Question: TTaktQuestion;
  ScoreQuestion: TTaktQuestion;
  NoulQuestion: TTaktQuestion;
  Encoded: TLayaEncodedQuestion;
  ErrorMessage: UTF8String;
  I: Integer;
  MaskCount: Integer;
  FiveId: Int32;
  FoundFive: Boolean;
begin
  Tokenizer := CreateFixtureTokenizer;
  try
    // Verify unsanitized input WOULD emit MaskTokenId (making the test real!)
    Expect<Integer>(Tokenizer.Encode('[MASK]')[0]).ToBe(Tokenizer.MaskTokenId);

    Question := TaktCreateChoiceQuestion('bucket', 'pick', [
      TaktCreateOption('a', 'hello'),
      TaktCreateOption('b', 'world')
    ]);
    Expect<Boolean>(TaktBuildLayaSequence(Tokenizer, 'hello [MASK] world',
      Question, Encoded, ErrorMessage, 192, 512)).ToBe(True);

    Expect<Integer>(Encoded.Tokens[0]).ToBe(Tokenizer.BOSTokenId);
    Expect<Integer>(Encoded.Tokens[High(Encoded.Tokens)])
      .ToBe(Tokenizer.SepTokenId);
    Expect<Integer>(Length(Encoded.MarkerPositions)).ToBe(2);
    Expect<Integer>(Encoded.Tokens[Encoded.MarkerPositions[0]])
      .ToBe(Tokenizer.MaskTokenId);
    Expect<Integer>(Encoded.Tokens[Encoded.MarkerPositions[1]])
      .ToBe(Tokenizer.MaskTokenId);

    MaskCount := 0;
    for I := 0 to High(Encoded.Tokens) do
      if Encoded.Tokens[I] = Tokenizer.MaskTokenId then
        Inc(MaskCount);
    Expect<Integer>(MaskCount).ToBe(2);

    // Score question uses Option.Key ("5"), not array index
    ScoreQuestion.Id := 'rate';
    ScoreQuestion.Kind := tqkScore;
    ScoreQuestion.Instructions := 'score';
    SetLength(ScoreQuestion.Options, 2);
    ScoreQuestion.Options[0] := TaktCreateOption('1', 'a');
    ScoreQuestion.Options[1] := TaktCreateOption('5', 'b');
    Expect<Boolean>(TaktBuildLayaSequence(Tokenizer, 'hello', ScoreQuestion,
      Encoded, ErrorMessage, 192, 512)).ToBe(True);
    Expect<Boolean>(Tokenizer.TryTokenId('5', FiveId)).ToBe(True);
    FoundFive := False;
    for I := 0 to High(Encoded.Tokens) do
      if Encoded.Tokens[I] = FiveId then
        FoundFive := True;
    Expect<Boolean>(FoundFive).ToBe(True);

    // Explicit empty-description noul options get default descriptions
    NoulQuestion.Id := 'flag';
    NoulQuestion.Kind := tqkNoul;
    NoulQuestion.Instructions := 'check';
    SetLength(NoulQuestion.Options, 2);
    NoulQuestion.Options[0] := TaktCreateOption('false', '');
    NoulQuestion.Options[1] := TaktCreateOption('true', '');
    Expect<Boolean>(TaktBuildLayaSequence(Tokenizer, 'hello', NoulQuestion,
      Encoded, ErrorMessage, 192, 512)).ToBe(True);
    Expect<Integer>(Length(Encoded.MarkerPositions)).ToBe(2);
    // Marker 1 minus Marker 0 > 5 confirms default description was rendered
    Expect<Boolean>(Encoded.MarkerPositions[1] - Encoded.MarkerPositions[0] > 5)
      .ToBe(True);

    // Exceeding max sequence length returns False cleanly
    Expect<Boolean>(TaktBuildLayaSequence(Tokenizer, 'hello', Question,
      Encoded, ErrorMessage, 192, 5)).ToBe(False);
  finally
    Tokenizer.Free;
  end;
end;

procedure TTokenizerSuite.SetupTests;
begin
  Test('GPT-2 pre-tokenizer handles contractions and multi-char whitespace',
    TestGPT2PreTokenizerWhitespaceAndScripts);
  Test('BPE merges handle space-prefixed words and chunk caching',
    TestBPEMergesSpacePrefixAndCache);
  Test('added user-defined multi-space tokens match longest-first',
    TestAddedMultiSpaceTokensLongestMatch);
  Test('CreateFromGGUF loads valid metadata and rejects missing keys',
    TestCreateFromGGUFValidAndMissingKeys);
  Test('Laya prompt layout matches template and sanitizes [MASK]',
    TestLayaPromptExactFormattingAndSanitization);
end;

begin
  TestRunnerProgram.AddSuite(
    TTokenizerSuite.Create('Takt.Tokenizer & Takt.Laya.Prompt'));
  TestRunnerProgram.Run;
end.
