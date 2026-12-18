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
    procedure TestCreateFromGGUFValidMissingAndOutOfRangeIds;
    procedure TestLayaPromptExactSequenceSanitizationAndTruncation;
  end;

function CreateFixtureTokenizer: TTaktBPETokenizer;
var
  SpaceMarker: UTF8String;
  Vocab: TUTF8StringArray;
  Merges: TUTF8StringArray;
  TokenTypes: TInt32Array;
  I: Integer;
begin
  SpaceMarker := TaktEncodeCodePointUTF8($120);
  Vocab := TUTF8StringArray.Create(
    '[UNK]', '[CLS]', '[SEP]', '[PAD]', '[MASK]',
    'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'k', 'l', 'm', 'n', 'o',
    'p', 'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z',
    ':', ' ', SpaceMarker, '0', '1', '5',
    'he', 'll', 'llo', 'hello',
    SpaceMarker + 'w', SpaceMarker + 'wo', SpaceMarker + 'wor',
    SpaceMarker + 'worl', SpaceMarker + 'world',
    'ch', 'cho', 'choi', 'choic', 'choice'
  );
  Merges := TUTF8StringArray.Create(
    'h e',
    'l l',
    'll o',
    'he llo',
    SpaceMarker + ' w',
    SpaceMarker + 'w o',
    SpaceMarker + 'wo r',
    SpaceMarker + 'wor l',
    SpaceMarker + 'worl d',
    'c h',
    'ch o',
    'cho i',
    'choi c',
    'choic e'
  );
  SetLength(TokenTypes, Length(Vocab));
  for I := 0 to High(TokenTypes) do
    TokenTypes[I] := 1;
  TokenTypes[4] := 4;
  Result := TTaktBPETokenizer.Create(Vocab, Merges, 1, 2, 2, 3, 4, 0,
    TokenTypes);
end;

procedure WriteUnsignedDoubleWord(const AStream: TStream;
  const AValue: UInt32);
begin
  AStream.WriteBuffer(AValue, SizeOf(AValue));
end;

procedure WriteUnsignedQuadWord(const AStream: TStream; const AValue: UInt64);
begin
  AStream.WriteBuffer(AValue, SizeOf(AValue));
end;

procedure WriteGGUFString(const AStream: TStream; const AText: UTF8String);
begin
  WriteUnsignedQuadWord(AStream, UInt64(Length(AText)));
  if Length(AText) > 0 then
    AStream.WriteBuffer(AText[1], Length(AText));
end;

procedure WriteTokenizerMetadataGGUF(const AStream: TStream;
  const ABOSId, AEOSId, APadId, AMaskId, AUnknownId: UInt32);
begin
  WriteUnsignedDoubleWord(AStream, $46554747);
  WriteUnsignedDoubleWord(AStream, 3);
  WriteUnsignedQuadWord(AStream, 0);
  WriteUnsignedQuadWord(AStream, 8);

  WriteGGUFString(AStream, 'tokenizer.ggml.model');
  WriteUnsignedDoubleWord(AStream, Ord(gvtString));
  WriteGGUFString(AStream, 'gpt2');

  WriteGGUFString(AStream, 'tokenizer.ggml.tokens');
  WriteUnsignedDoubleWord(AStream, Ord(gvtArray));
  WriteUnsignedDoubleWord(AStream, Ord(gvtString));
  WriteUnsignedQuadWord(AStream, 5);
  WriteGGUFString(AStream, '[UNK]');
  WriteGGUFString(AStream, '[CLS]');
  WriteGGUFString(AStream, '[SEP]');
  WriteGGUFString(AStream, '[PAD]');
  WriteGGUFString(AStream, '[MASK]');

  WriteGGUFString(AStream, 'tokenizer.ggml.merges');
  WriteUnsignedDoubleWord(AStream, Ord(gvtArray));
  WriteUnsignedDoubleWord(AStream, Ord(gvtString));
  WriteUnsignedQuadWord(AStream, 0);

  WriteGGUFString(AStream, 'tokenizer.ggml.bos_token_id');
  WriteUnsignedDoubleWord(AStream, Ord(gvtUInt32));
  WriteUnsignedDoubleWord(AStream, ABOSId);

  WriteGGUFString(AStream, 'tokenizer.ggml.eos_token_id');
  WriteUnsignedDoubleWord(AStream, Ord(gvtUInt32));
  WriteUnsignedDoubleWord(AStream, AEOSId);

  WriteGGUFString(AStream, 'tokenizer.ggml.padding_token_id');
  WriteUnsignedDoubleWord(AStream, Ord(gvtUInt32));
  WriteUnsignedDoubleWord(AStream, APadId);

  WriteGGUFString(AStream, 'tokenizer.ggml.mask_token_id');
  WriteUnsignedDoubleWord(AStream, Ord(gvtUInt32));
  WriteUnsignedDoubleWord(AStream, AMaskId);

  WriteGGUFString(AStream, 'tokenizer.ggml.unknown_token_id');
  WriteUnsignedDoubleWord(AStream, Ord(gvtUInt32));
  WriteUnsignedDoubleWord(AStream, AUnknownId);
end;

procedure TTokenizerSuite.TestGPT2PreTokenizerWhitespaceAndScripts;
var
  Chunks: TUTF8StringArray;
  JapaneseCoffee: UTF8String;
  PersianFather: UTF8String;
  MicroSeconds: UTF8String;
  SquareMeters: UTF8String;
  PersianDigits: UTF8String;
begin
  Chunks := TaktSplitGPT2PreTokens('Hello, world! It''s 2026.');
  Expect<Integer>(Length(Chunks)).ToBe(8);
  Expect<string>(string(Chunks[0])).ToBe('Hello');
  Expect<string>(string(Chunks[2])).ToBe(' world');
  Expect<string>(string(Chunks[5])).ToBe('''s');

  Chunks := TaktSplitGPT2PreTokens('foo' + #10#10 + 'bar');
  Expect<Integer>(Length(Chunks)).ToBe(4);
  Expect<string>(string(Chunks[1])).ToBe(#10);
  Expect<string>(string(Chunks[2])).ToBe(#10);

  Chunks := TaktSplitGPT2PreTokens('x' + #13#10 + 'Y');
  Expect<Integer>(Length(Chunks)).ToBe(4);
  Expect<string>(string(Chunks[1])).ToBe(#13);
  Expect<string>(string(Chunks[2])).ToBe(#10);

  Chunks := TaktSplitGPT2PreTokens('a ' + #10#9 + 'b');
  Expect<Integer>(Length(Chunks)).ToBe(4);
  Expect<string>(string(Chunks[1])).ToBe(' ' + #10);
  Expect<string>(string(Chunks[2])).ToBe(#9);

  // Non-Latin scripts and Unicode letter/number classes
  JapaneseCoffee := TaktEncodeCodePointUTF8($30B3) +
    TaktEncodeCodePointUTF8($30FC) + TaktEncodeCodePointUTF8($30D2) +
    TaktEncodeCodePointUTF8($30FC);
  Chunks := TaktSplitGPT2PreTokens(JapaneseCoffee);
  Expect<Integer>(Length(Chunks)).ToBe(1);

  PersianFather := TaktEncodeCodePointUTF8($067E) +
    TaktEncodeCodePointUTF8($062F) + TaktEncodeCodePointUTF8($0631);
  Chunks := TaktSplitGPT2PreTokens(PersianFather);
  Expect<Integer>(Length(Chunks)).ToBe(1);

  MicroSeconds := TaktEncodeCodePointUTF8($00B5) + 's';
  Chunks := TaktSplitGPT2PreTokens(MicroSeconds);
  Expect<Integer>(Length(Chunks)).ToBe(1);

  SquareMeters := 'm' + TaktEncodeCodePointUTF8($00B2);
  Chunks := TaktSplitGPT2PreTokens(SquareMeters);
  Expect<Integer>(Length(Chunks)).ToBe(2);

  PersianDigits := TaktEncodeCodePointUTF8($06F1) +
    TaktEncodeCodePointUTF8($06F2) + TaktEncodeCodePointUTF8($06F3) + '!';
  Chunks := TaktSplitGPT2PreTokens(PersianDigits);
  Expect<Integer>(Length(Chunks)).ToBe(2);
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

procedure TTokenizerSuite.TestCreateFromGGUFValidMissingAndOutOfRangeIds;
var
  Stream: TMemoryStream;
  GGUF: TTaktGGUFFile;
  Tokenizer: TTaktBPETokenizer;
  Rejected: Boolean;
begin
  // Valid GGUF tokenizer metadata
  Stream := TMemoryStream.Create;
  try
    WriteTokenizerMetadataGGUF(Stream, 1, 2, 3, 4, 0);
    GGUF := TTaktGGUFFile.CreateFromStream(Stream, False);
    try
      Tokenizer := TTaktBPETokenizer.CreateFromGGUF(GGUF);
      try
        Expect<Integer>(Tokenizer.VocabSize).ToBe(5);
        Expect<Integer>(Tokenizer.BOSTokenId).ToBe(1);
        Expect<Integer>(Tokenizer.SeparatorTokenId).ToBe(2);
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

  // Out-of-range UInt32 ($FFFFFFFF) special token id must be rejected
  Stream := TMemoryStream.Create;
  try
    WriteTokenizerMetadataGGUF(Stream, $FFFFFFFF, 2, 3, 4, 0);
    GGUF := TTaktGGUFFile.CreateFromStream(Stream, False);
    try
      Rejected := False;
      try
        Tokenizer := TTaktBPETokenizer.CreateFromGGUF(GGUF);
        Tokenizer.Free;
      except
        on Error: Exception do
          Rejected := Pos('out of vocab range', LowerCase(Error.Message)) > 0;
      end;
      Expect<Boolean>(Rejected).ToBe(True);
    finally
      GGUF.Free;
    end;
  finally
    Stream.Free;
  end;

  // Missing required keys must raise
  Stream := TMemoryStream.Create;
  try
    WriteUnsignedDoubleWord(Stream, $46554747);
    WriteUnsignedDoubleWord(Stream, 3);
    WriteUnsignedQuadWord(Stream, 0);
    WriteUnsignedQuadWord(Stream, 1);
    WriteGGUFString(Stream, 'tokenizer.ggml.model');
    WriteUnsignedDoubleWord(Stream, Ord(gvtString));
    WriteGGUFString(Stream, 'gpt2');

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

procedure TTokenizerSuite.TestLayaPromptExactSequenceSanitizationAndTruncation;
var
  Tokenizer: TTaktBPETokenizer;
  Question: TTaktQuestion;
  ScoreQuestion: TTaktQuestion;
  NoulQuestion: TTaktQuestion;
  ManyOptionsQuestion: TTaktQuestion;
  Encoded: TLayaEncodedQuestion;
  ExpectedHead: TInt32Array;
  ExpectedState: TInt32Array;
  ErrorMessage: UTF8String;
  I: Integer;
  MaskCount: Integer;
  FiveId: Int32;
  FoundFive: Boolean;
  Options: array of TTaktOption;
begin
  Tokenizer := CreateFixtureTokenizer;
  try
    Expect<Integer>(Tokenizer.Encode('[MASK]')[0]).ToBe(Tokenizer.MaskTokenId);

    Question := TaktCreateChoiceQuestion('bucket', 'pick', [
      TaktCreateOption('a', 'hello'),
      TaktCreateOption('b', 'world')
    ]);
    Expect<Boolean>(TaktBuildLayaSequence(Tokenizer, 'hello [MASK] world',
      Question, Encoded, ErrorMessage, 192, 512)).ToBe(True);

    // Assert exact head tokens after [CLS]
    ExpectedHead := Tokenizer.Encode('choice question: pick');
    Expect<Integer>(Encoded.Tokens[0]).ToBe(Tokenizer.BOSTokenId);
    for I := 0 to High(ExpectedHead) do
      Expect<Integer>(Encoded.Tokens[1 + I]).ToBe(ExpectedHead[I]);
    Expect<Integer>(Encoded.Tokens[1 + Length(ExpectedHead)])
      .ToBe(Tokenizer.SeparatorTokenId);
    Expect<Integer>(Encoded.MarkerPositions[0])
      .ToBe(2 + Length(ExpectedHead));

    // Assert exact sanitized state tokens before final [SEP]
    ExpectedState := Tokenizer.Encode('hello   world');
    Expect<Integer>(Encoded.Tokens[High(Encoded.Tokens)])
      .ToBe(Tokenizer.SeparatorTokenId);
    for I := 0 to High(ExpectedState) do
      Expect<Integer>(Encoded.Tokens[Length(Encoded.Tokens) - 1 -
        Length(ExpectedState) + I]).ToBe(ExpectedState[I]);

    MaskCount := 0;
    for I := 0 to High(Encoded.Tokens) do
      if Encoded.Tokens[I] = Tokenizer.MaskTokenId then
        Inc(MaskCount);
    Expect<Integer>(MaskCount).ToBe(2);

    // Score question uses Option.Key ("5")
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
    Expect<Boolean>(Encoded.MarkerPositions[1] - Encoded.MarkerPositions[0] > 5)
      .ToBe(True);

    // Option-budget truncation: 4 long options under MaxHeadTokens = 40 shrink
    // each option to Max(4, (40 - 16) div 4) = 6 tokens
    SetLength(Options, 4);
    for I := 0 to 3 do
      Options[I] := TaktCreateOption(UTF8String('k' + IntToStr(I)),
        'abcdefghijabcdefghij');
    ManyOptionsQuestion := TaktCreateChoiceQuestion('many', 'pick', Options);
    Expect<Boolean>(TaktBuildLayaSequence(Tokenizer, 'hello',
      ManyOptionsQuestion, Encoded, ErrorMessage, 40, 512)).ToBe(True);
    Expect<Integer>(Encoded.MarkerPositions[1] - Encoded.MarkerPositions[0])
      .ToBe(6);

    // Exceeding max sequence length returns False cleanly
    Expect<Boolean>(TaktBuildLayaSequence(Tokenizer, 'hello', Question,
      Encoded, ErrorMessage, 192, 5)).ToBe(False);
  finally
    Tokenizer.Free;
  end;
end;

procedure TTokenizerSuite.SetupTests;
begin
  Test('GPT-2 pre-tokenizer handles whitespace and Unicode scripts',
    TestGPT2PreTokenizerWhitespaceAndScripts);
  Test('BPE merges handle space-prefixed words and chunk caching',
    TestBPEMergesSpacePrefixAndCache);
  Test('added user-defined multi-space tokens match longest-first',
    TestAddedMultiSpaceTokensLongestMatch);
  Test('CreateFromGGUF validates missing and out-of-range special token ids',
    TestCreateFromGGUFValidMissingAndOutOfRangeIds);
  Test('Laya prompt matches exact sequence, sanitizes [MASK], and truncates',
    TestLayaPromptExactSequenceSanitizationAndTruncation);
end;

begin
  TestRunnerProgram.AddSuite(
    TTokenizerSuite.Create('Takt.Tokenizer & Takt.Laya.Prompt'));
  TestRunnerProgram.Run;
end.
