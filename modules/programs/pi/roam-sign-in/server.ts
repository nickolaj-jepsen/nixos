import { contribute, defineFacet } from "@earendil-works/pi-roam/v1";
import { PageHeadScripts, People } from "@earendil-works/pi-roam/v1/server";
import {
  SIGN_IN_PREFIX,
  SignInFlow,
  SignInProviders,
} from "@earendil-works/pi-roam/v1/server/sign-in";
import { messages } from "./messages.ts";
import { Oidc } from "./oidc.ts";
import { signedOutScript, signInPage } from "./page.ts";
import { signInPlugin } from "./plugin.ts";
// Written by ../roam.nix.
import settings from "./settings.json" with { type: "json" };

const PROVIDER = "kanidm";
const PATH = `${SIGN_IN_PREFIX}${PROVIDER}/`;

export default defineFacet((host) => {
  const oidc = new Oidc(settings);
  contribute(host, signInPlugin.id("kanidm"), (self) => {
    self.contribute(PageHeadScripts, {
      source: signedOutScript(new URL(settings.redirectUri).origin, PATH),
      when: "signedOut",
    });
    self.contribute(SignInProviders, {
      name: PROVIDER,
      title: messages.message("title"),
      routes: {
        "GET /": async (request) => ({ kind: "html", body: signInPage(PATH, request.nonce) }),
        "POST /": async (request, ctx) => {
          const body = (await request.json()) as {
            readonly state?: unknown;
            readonly code?: unknown;
          } | null;
          if (typeof body?.state !== "string" || typeof body.code !== "string") {
            return { kind: "json", value: await oidc.start() };
          }
          const subject = await oidc.finish(body.state, body.code);
          if (subject === undefined) return { kind: "error", status: 403 };
          const owner = await (await ctx.get(People, {})).owner({}, ctx);
          const flow = await ctx.get(SignInFlow, {});
          await flow.identify({ provider: PROVIDER, subject, person: owner.person }, ctx);
          const done = await flow.complete(
            {
              provider: PROVIDER,
              subject,
              name: owner.name,
              makes: "none",
              label: "",
              kind: "browser",
            },
            ctx,
          );
          if (done.kind !== "signed-in") return { kind: "error", status: 403 };
          return { kind: "json", value: { token: done.issued.token } };
        },
      },
    });
  });
});
