{
  lib,
  stdenv,
  fetchFromGitHub,
  makeWrapper,
  python3,
}:
stdenv.mkDerivation {
  pname = "genai2openai";
  version = "0.1.0-unstable-2026-12-13";

  src = fetchFromGitHub {
    owner = "ShanghaitechGeekPie";
    repo = "GenAI2OpenAI";
    rev = "68f98a962a828e6bbd424da446834a6da6db6b85";
    hash = "sha256-G4maFLxiNdIVBSnacW7FgLvHHSmN55ohsxUgvYnzGyI=";
  };

  nativeBuildInputs = [ makeWrapper ];

  dontBuild = true;

  postPatch = ''
    substituteInPlace main.py \
      --replace-fail "app.run(host='0.0.0.0', port=args.port, debug=False)" \
        "app.run(host='::', port=args.port, debug=False)"
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p $out/lib/genai2openai
    cp -r main.py utility $out/lib/genai2openai/
    makeWrapper ${python3.withPackages (ps: with ps; [ flask flask-cors pycryptodome rich requests ])}/bin/python \
      $out/bin/genai2openai \
      --add-flags "$out/lib/genai2openai/main.py"

    runHook postInstall
  '';

  meta = {
    description = "OpenAI-compatible API for the ShanghaiTech GenAI platform";
    homepage = "https://github.com/ShanghaitechGeekPie/GenAI2OpenAI";
    license = lib.licenses.mit;
    mainProgram = "genai2openai";
  };
}
