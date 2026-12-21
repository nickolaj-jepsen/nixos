// The authorization code flow with PKCE, for a public client: no secret to keep from the agents,
// which run as the server's user.
import { createHash, randomBytes } from "node:crypto";

export type Settings = {
  readonly issuer: string;
  readonly clientId: string;
  readonly redirectUri: string;
  /** The one `preferred_username` that is this Pi's owner. */
  readonly username: string;
};

type Discovery = {
  readonly issuer: string;
  readonly authorization_endpoint: string;
  readonly token_endpoint: string;
};
type Started = { readonly verifier: string; readonly nonce: string; readonly expiresAt: number };

const LOGIN_MS = 10 * 60_000;
const MAX_STARTED = 100;

const random = () => randomBytes(32).toString("base64url");

export class Oidc {
  readonly #settings: Settings;
  /** Logins under way by `state`, the oldest first. */
  readonly #started = new Map<string, Started>();

  constructor(settings: Settings) {
    this.#settings = settings;
  }

  /** Starts a login: where the browser goes, and the `state` it has to come back with. */
  async start(): Promise<{ readonly to: string; readonly state: string }> {
    const { authorization_endpoint } = await this.#discover();
    // Anyone may start one, so they are bounded.
    for (const [state, { expiresAt }] of this.#started) {
      if (expiresAt > Date.now() && this.#started.size < MAX_STARTED) break;
      this.#started.delete(state);
    }
    const state = random();
    const verifier = random();
    const nonce = random();
    this.#started.set(state, { verifier, nonce, expiresAt: Date.now() + LOGIN_MS });
    const to = new URL(authorization_endpoint);
    to.search = new URLSearchParams({
      response_type: "code",
      client_id: this.#settings.clientId,
      redirect_uri: this.#settings.redirectUri,
      scope: "openid profile",
      state,
      nonce,
      code_challenge: createHash("sha256").update(verifier).digest("base64url"),
      code_challenge_method: "S256",
    }).toString();
    return { to: to.href, state };
  }

  /** Ends the login `state` with its `code`: the owner's subject, or `undefined` for anyone else. */
  async finish(state: string, code: string): Promise<string | undefined> {
    const started = this.#started.get(state);
    this.#started.delete(state);
    if (started === undefined || started.expiresAt <= Date.now()) {
      throw new Error("unknown or expired login");
    }
    const { token_endpoint } = await this.#discover();
    const { id_token } = await fetchJson<{ readonly id_token?: unknown }>(token_endpoint, {
      method: "POST",
      body: new URLSearchParams({
        grant_type: "authorization_code",
        code,
        client_id: this.#settings.clientId,
        redirect_uri: this.#settings.redirectUri,
        code_verifier: started.verifier,
      }),
    });
    if (typeof id_token !== "string") throw new Error("the token answer has no ID token");
    // The signature is not checked: the token comes from the issuer itself, over TLS
    // (OpenID Connect Core 3.1.3.7, rule 6). Never take one from the browser here.
    const claims = JSON.parse(Buffer.from(id_token.split(".")[1] ?? "", "base64url").toString());
    const valid =
      claims.iss === this.#settings.issuer &&
      [claims.aud].flat().includes(this.#settings.clientId) &&
      typeof claims.exp === "number" &&
      claims.exp * 1000 > Date.now() &&
      claims.nonce === started.nonce &&
      typeof claims.sub === "string";
    if (!valid) throw new Error("the ID token is not for this login");
    return claims.preferred_username === this.#settings.username ? claims.sub : undefined;
  }

  async #discover(): Promise<Discovery> {
    const { issuer } = this.#settings;
    const found = await fetchJson<Discovery>(`${issuer}/.well-known/openid-configuration`);
    if (found.issuer !== issuer) throw new Error("the discovery document names another issuer");
    return found;
  }
}

async function fetchJson<T>(url: string, init?: RequestInit): Promise<T> {
  const response = await fetch(url, { ...init, signal: AbortSignal.timeout(10_000) });
  if (!response.ok) throw new Error(`${new URL(url).pathname} answered ${response.status}`);
  return (await response.json()) as T;
}
