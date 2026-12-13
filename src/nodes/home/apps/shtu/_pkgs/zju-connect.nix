{
  buildGoModule,
  fetchFromGitHub,
}:
buildGoModule {
  name = "zju-connect";
  vendorHash = "sha256-nb6QOhFDj3ula+hQIF2YSQC25iiS66wDMNz9MdBpiD8=";
  src = fetchFromGitHub {
    owner = "Mythologyli";
    repo = "zju-connect";
    rev = "4031c52214478d4082189b778ffc6e9744f1d256";
    hash = "sha256-8jIGwMd4HD2EYCDYW7CN/vogaWUucAIDCYNesjSEA7Y=";
  };
  meta.mainProgram = "zju-connect";
}
