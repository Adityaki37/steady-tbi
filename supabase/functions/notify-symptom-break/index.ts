// Steady: fictional-data prototype Edge Function (Deno).
//
// Caregiver-triggered cross-device push. A symptom-break check-in fires the
// database trigger private.notify_symptom_break(), which invokes this function
// with the saved check-in ID. The function resolves the circle owner and their
// registered devices before sending the alert.
//
// NO SECRETS ARE COMMITTED. All credentials are read ONLY from Deno.env and must
// be provided via `supabase secrets set` (see README.md in this directory).
// Live APNs delivery requires a PAID Apple Developer account and a real APNs
// auth key (.p8). Never commit a .p8 or any key/team/bundle value to the repo.

// Calm copy shown to the survivor. Intentionally gentle and non-alarming.
const MESSAGE =
  "A caregiver noticed a possible symptom and suggests taking a break.";

type PushEnvironment = "sandbox" | "production";

interface IncomingToken {
  token: string;
  environment: PushEnvironment;
}
const CHECK_IN_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const encoder = new TextEncoder();

const env = (name: string): string => {
  const value = Deno.env.get(name);
  if (!value) throw new Error(`Missing required secret: ${name}`);
  return value;
};

// APNs host per token environment. Sandbox tokens go to the sandbox gateway.
const apnsHost = (environment: PushEnvironment): string =>
  environment === "production"
    ? "https://api.push.apple.com"
    : "https://api.sandbox.push.apple.com";

// Import the .p8 PKCS#8 private key contents (ES256) for signing the APNs JWT.
async function importPrivateKey(pem: string): Promise<CryptoKey> {
  // Strip the PKCS#8 PEM header/footer and whitespace, leaving base64 DER.
  const marker = (edge: string) => `-----${edge} PRIVATE KEY-----`;
  const body = pem
    .replace(/\\n/g, "\n")
    .replace(marker("BEGIN"), "")
    .replace(marker("END"), "")
    .replace(/\s+/g, "");
  const der = Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
  return await crypto.subtle.importKey(
    "pkcs8",
    der,
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
}

async function signProviderToken(environment: PushEnvironment, issuedAt: number): Promise<string> {
  const scopedPrefix = `APNS_${environment.toUpperCase()}`;
  const prefix = Deno.env.get(`${scopedPrefix}_KEY_ID`) || Deno.env.get(`${scopedPrefix}_PRIVATE_KEY`)
    ? scopedPrefix
    : "APNS";
  const key = await importPrivateKey(env(`${prefix}_PRIVATE_KEY`));
  const encode = (value: string) =>
    btoa(value).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  const header = encode(JSON.stringify({ alg: "ES256", kid: env(`${prefix}_KEY_ID`) }));
  const claims = encode(JSON.stringify({ iss: env("APNS_TEAM_ID"), iat: issuedAt }));
  const input = `${header}.${claims}`;
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    key,
    encoder.encode(input),
  );
  return `${input}.${encode(String.fromCharCode(...new Uint8Array(signature)))}`;
}

const providerTokens = new Map<PushEnvironment, { issuedAt: number; value: Promise<string> }>();
function apnsAuthToken(environment: PushEnvironment): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const cached = providerTokens.get(environment);
  // APNs rejects tokens that expire or are rotated too frequently on a connection.
  if (cached && now - cached.issuedAt < 45 * 60) return cached.value;
  const value = signProviderToken(environment, now).catch((error) => {
    providerTokens.delete(environment);
    throw error;
  });
  providerTokens.set(environment, { issuedAt: now, value });
  return value;
}

async function readRows<Row>(table: string, query: Record<string, string>): Promise<Row[]> {
  const url = new URL(`/rest/v1/${table}`, env("SUPABASE_URL"));
  url.search = new URLSearchParams(query).toString();
  const serviceKey = env("SUPABASE_SERVICE_ROLE_KEY");
  const response = await fetch(url, {
    headers: { apikey: serviceKey, Authorization: `Bearer ${serviceKey}` },
    signal: AbortSignal.timeout(4000),
  });
  if (!response.ok) throw new Error(`${table}: HTTP ${response.status}`);
  return await response.json();
}

Deno.serve(async (req: Request): Promise<Response> => {
  if (req.method !== "POST") {
    return new Response("Method not allowed", { status: 405 });
  }
  const webhookSecret = Deno.env.get("SYMPTOM_BREAK_WEBHOOK_SECRET");
  const timestamp = req.headers.get("x-steady-webhook-timestamp") ?? "";
  const signature = req.headers.get("x-steady-webhook-signature") ?? "";
  const age = Math.floor(Date.now() / 1000) - Number(timestamp);
  if (!webhookSecret || !/^\d{10}$/.test(timestamp) || age < -15 || age > 120 ||
      !/^[0-9a-f]{64}$/.test(signature)) {
    return new Response("Unauthorized", { status: 401 });
  }

  let payload: { check_in_id?: unknown } | null;
  try {
    payload = await req.json();
  } catch {
    return new Response("Invalid JSON body", { status: 400 });
  }
  const checkInID = payload?.check_in_id;
  if (typeof checkInID !== "string" || !CHECK_IN_ID.test(checkInID)) {
    return new Response("Invalid check_in_id", { status: 400 });
  }
  const webhookKey = await crypto.subtle.importKey(
    "raw", encoder.encode(webhookSecret), { name: "HMAC", hash: "SHA-256" }, false, ["verify"],
  );
  const bytes = Uint8Array.from(signature.match(/../g)!, (pair) => parseInt(pair, 16));
  if (!await crypto.subtle.verify("HMAC", webhookKey, bytes, encoder.encode(`${checkInID}.${timestamp}`))) {
    return new Response("Unauthorized", { status: 401 });
  }

  let checkIn;
  let tokens: IncomingToken[];
  try {
    [checkIn] = await readRows<{ circle_id: string; circles: { owner_id: string } }>("check_ins", {
      select: "circle_id,circles!inner(owner_id)",
      id: `eq.${checkInID}`,
      category: "eq.symptom_break",
    });
    if (!checkIn) return new Response(null, { status: 204 });
    tokens = await readRows<IncomingToken>("device_tokens", {
      select: "token,environment",
      user_id: `eq.${checkIn.circles.owner_id}`,
      platform: "eq.ios",
    });
  } catch (error) {
    console.error("Symptom-break recipient lookup failed", error instanceof Error ? error.message : "");
    return new Response("Recipient lookup failed", { status: 500 });
  }
  if (tokens.length === 0) {
    return new Response(JSON.stringify({ sent: 0, reason: "no tokens" }), {
      status: 200,
      headers: { "Content-Type": "application/json" },
    });
  }

  let bundleId: string;
  try {
    bundleId = env("APNS_BUNDLE_ID");
  } catch (error) {
    console.error("APNs provider configuration is unavailable", error instanceof Error ? error.message : "");
    return new Response("APNs provider configuration is unavailable", { status: 503 });
  }
  const body = JSON.stringify({
    aps: {
      alert: { title: "Steady", body: MESSAGE },
      sound: "default",
    },
    category: "symptom_break",
    check_in_id: checkInID,
    circle_id: checkIn.circle_id,
  });

  const results = await Promise.all(tokens.map(async (entry) => {
    const environment = entry.environment === "production"
      ? "production"
      : "sandbox";
    let authToken: string;
    try {
      authToken = await apnsAuthToken(environment);
    } catch (error) {
      console.error("APNs provider configuration is unavailable", environment, error instanceof Error ? error.message : "");
      return { reason: "APNs provider configuration is unavailable", configuration: true };
    }
    try {
      const resp = await fetch(`${apnsHost(environment)}/3/device/${entry.token}`, {
        method: "POST",
        headers: {
          "authorization": `bearer ${authToken}`,
          "apns-topic": bundleId,
          "apns-push-type": "alert",
          "content-type": "application/json",
          "apns-collapse-id": checkInID,
        },
        body,
        signal: AbortSignal.timeout(10000),
      });
      if (resp.ok) return null;
      const failure = await resp.json().catch(() => null);
      return { status: resp.status, reason: failure?.reason ?? "unknown" };
    } catch {
      return { reason: "APNs transport failed" };
    }
  }));
  const failures = results.filter((failure) => failure !== null);
  if (failures.length) console.error("Symptom-break APNs delivery failures", failures);
  const sent = tokens.length - failures.length;

  const status = sent > 0 ? 200 : failures.every((failure) => failure.configuration) ? 503 : 502;
  return Response.json({ sent, failures }, { status });
});
