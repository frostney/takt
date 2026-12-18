program Takt.Tokenizer.Test;

{$I Takt.Shared.inc}

uses
  SysUtils,

  Takt.Engine,
  Takt.GGUF,
  Takt.Laya.Prompt,
  Takt.Tokenizer,
  TestingPascalLibrary;

type
  TTokenizerSuite = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestGPT2PreTokenizerSplitting;
    procedure TestBPEMergesAndSpaceEncoding;
    procedure TestAddedMultiSpaceTokensLongestMatch;
    procedure TestLayaPromptLayoutAndMaskSanitization;
  end;

function CreateTinyTokenizer: TTaktBPETokenizer;
const
  G_SPACE = #$C4#$A0;
var
  Vocab: TUTF8StringArray;
  Merges: TUTF8StringArray;
begin
  // Minimal GPT-2 BPE vocab covering ASCII letters/digits/punct + merged words
  Vocab := TUTF8StringArray.Create(
    '[UNK]', '[CLS]', '[SEP]', '[PAD]', '[MASK]',
    'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'k', 'l', 'm', 'n', 'o',
    'p', 'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z',
    ':', ' ', G_SPACE, '0', '1',
    'he', 'll', 'llo', 'hello',
    G_SPACE + 'w', G_SPACE + 'wo', G_SPACE + 'world',
    'ch', 'cho', 'choi', 'choic', 'choice'
  );
  Merges := TUTF8StringArray.Create(
    'h e',
    'l l',
    'll o',
    'he llo',
    G_SPACE + ' w',
    G_SPACE + 'w o',
    G_SPACE + 'wo r',
    'c h',
    'ch o',
    'cho i',
    'choi c',
    'choic e'
  );
  Result := TTaktBPETokenizer.Create(Vocab, Merges, 1, 2, 2, 3, 4, 0);
end;

procedure TTokenizerSuite.TestGPT2PreTokenizerSplitting;
var
  Chunks: TUTF8StringArray;
begin
  Chunks := TaktSplitGPT2PreTokens('Hello, world! It''s 2026.');
  Expect<Integer>(Length(Chunks)).ToBe(8);
  Expect<string>(string(Chunks[0])).ToBe('Hello');
  Expect<string>(string(Chunks[1])).ToBe(',');
  Expect<string>(string(Chunks[2])).ToBe(' world');
  Expect<string>(string(Chunks[3])).ToBe('!');
  Expect<string>(string(Chunks[4])).ToBe(' It');
  Expect<string>(string(Chunks[5])).ToBe('''s');
  Expect<string>(string(Chunks[6])).ToBe(' 2026');
  Expect<string>(string(Chunks[7])).ToBe('.');
end;

procedure TTokenizerSuite.TestBPEMergesAndSpaceEncoding;
var
  Tokenizer: TTaktBPETokenizer;
  Tokens: TInt32Array;
  HelloId: Int32;
begin
  Tokenizer := CreateTinyTokenizer;
  try
    Expect<Boolean>(Tokenizer.TryTokenId('hello', HelloId)).ToBe(True);
    Tokens := Tokenizer.Encode('hello');
    Expect<Integer>(Length(Tokens)).ToBe(1);
    Expect<Integer>(Tokens[0]).ToBe(HelloId);

    Tokens := Tokenizer.Encode('choice');
    Expect<Integer>(Length(Tokens)).ToBe(1);
    Expect<string>(string(Tokenizer.TokenText(Tokens[0]))).ToBe('choice');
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

procedure TTokenizerSuite.TestLayaPromptLayoutAndMaskSanitization;
var
  Tokenizer: TTaktBPETokenizer;
  Question: TTaktQuestion;
  Encoded: TLayaEncodedQuestion;
  ErrorMessage: UTF8String;
  I: Integer;
  MaskCount: Integer;
begin
  Tokenizer := CreateTinyTokenizer;
  try
    Question := TaktCreateChoiceQuestion('bucket', 'pick', [
      TaktCreateOption('a', 'hello'),
      TaktCreateOption('b', 'world')
    ]);
    Expect<Boolean>(TaktBuildLayaSequence(Tokenizer, 'hello [MASK] world',
      Question, 192, 512, Encoded, ErrorMessage)).ToBe(True);

    Expect<Integer>(Encoded.QuestionTypeIndex).ToBe(0);
    Expect<Integer>(Encoded.Tokens[0]).ToBe(Tokenizer.BosTokenId);
    Expect<Integer>(Encoded.Tokens[High(Encoded.Tokens)])
      .ToBe(Tokenizer.SepTokenId);
    Expect<Integer>(Length(Encoded.MarkerPositions)).ToBe(2);
    Expect<Integer>(Encoded.Tokens[Encoded.MarkerPositions[0]])
      .ToBe(Tokenizer.MaskTokenId);
    Expect<Integer>(Encoded.Tokens[Encoded.MarkerPositions[1]])
      .ToBe(Tokenizer.MaskTokenId);

    // Ensure injected '[MASK]' in state was sanitized so only option markers
    // carry the mask token id.
    MaskCount := 0;
    for I := 0 to High(Encoded.Tokens) do
      if Encoded.Tokens[I] = Tokenizer.MaskTokenId then
        Inc(MaskCount);
    Expect<Integer>(MaskCount).ToBe(2);
  finally
    Tokenizer.Free;
  end;
end;

procedure TTokenizerSuite.SetupTests;
begin
  Test('GPT-2 pre-tokenizer splits words, contractions, and digits',
    TestGPT2PreTokenizerSplitting);
  Test('BPE merge ranks produce expected token ids',
    TestBPEMergesAndSpaceEncoding);
  Test('added user-defined multi-space tokens match longest-first',
    TestAddedMultiSpaceTokensLongestMatch);
  Test('Laya prompt layout places markers and sanitizes state',
    TestLayaPromptLayoutAndMaskSanitization);
end;

begin
  TestRunnerProgram.AddSuite(
    TTokenizerSuite.Create('Takt.Tokenizer & Takt.Laya.Prompt'));
  TestRunnerProgram.Run;
end.
