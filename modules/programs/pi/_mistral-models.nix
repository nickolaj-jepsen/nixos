# Mistral 5 (public preview), from docs.mistral.ai/models and its pricing page.
# Effort levels from the API's 400 on `medium`: low, high and max, and no off.
let
  mistral5 = {
    id,
    name,
    input,
    output,
    cacheRead,
  }: {
    inherit id name;
    api = "mistral-conversations";
    baseUrl = "https://api.mistral.ai";
    reasoning = true;
    input = ["text" "image"];
    contextWindow = 1048576;
    maxTokens = 262144;
    cost = {
      inherit input output cacheRead;
      cacheWrite = 0;
    };
    thinkingLevelMap = {
      off = null;
      minimal = null;
      low = "low";
      medium = null;
      high = "high";
      xhigh = null;
      max = "max";
    };
  };
in [
  (mistral5 {
    id = "mistral-5-flash";
    name = "Mistral 5 Flash";
    input = 0.21;
    output = 0.6;
    cacheRead = 0.025;
  })
  (mistral5 {
    id = "mistral-5-nano";
    name = "Mistral 5 Nano";
    input = 0.105;
    output = 0.3;
    cacheRead = 0.0125;
  })
]
