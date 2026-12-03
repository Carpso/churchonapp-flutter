// Lenco v2 gateway client for Church On App.
// Server-side only; the secret API token never reaches Flutter/web.
// Docs: https://lenco-api.readme.io/v2.0
//
// Same Lenco account as DropOff (shared Carpso wallet), but with
// ChurchOnApp's own settlement/coa_payments anchors and invariants.
// Lives alongside Lipila code for reversibility; PAYMENT_GATEWAY=lenco
// routes new money movement here.

import { sanitizeNarration } from "./sanitize.ts";

export type LencoEnv = {
  get(key: string): string | undefined;
};

export interface LencoInitResult {
  ok: boolean;
  gateway: "lenco";
  reference?: string;
  lencoReference?: string;
  raw?: string;
  status: number;
}

export interface LencoStatus {
  status: "pending" | "success" | "failed";
  reason?: string;
  fee?: number;
}

function envGet(env: LencoEnv | undefined, key: string): string {
  try {
    const v = env?.get?.(key);
    if (typeof v === "string" && v.trim()) return v.trim();
  } catch { /* ignore */ }
  try {
    // @ts-ignore Deno global in Edge Functions
    const v = Deno?.env?.get?.(key);
    if (typeof v === "string" && v.trim()) return v.trim();
  } catch { /* ignore */ }
  return "";
}

export function lencoBase(env?: LencoEnv): string {
  const mode = envGet(env, "LENCO_ENV").toLowerCase();
  if (mode === "production") return "https://api.lenco.co/access/v2";
  if (mode === "sandbox") return "https://sandbox.lenco.co/access/v2";
  const base = envGet(env, "LENCO_BASE_URL");
  return base ? base.replace(/\/+$/, "") : "https://api.lenco.co/access/v2";
}

export function lencoApiKey(env?: LencoEnv): string {
  return envGet(env, "LENCO_API_KEY").replace(/^["']|["']$/g, "");
}

export function lencoAccountId(env?: LencoEnv): string {
  return envGet(env, "LENCO_ACCOUNT_ID");
}

export function lencoConfigured(env?: LencoEnv): boolean {
  return !!lencoBase(env) && !!lencoApiKey(env) && !!lencoAccountId(env);
}

export function normalizeZmPhone(phoneRaw: string): string {
  let s = String(phoneRaw ?? "").replace(/\D/g, "");
  if (s.startsWith("0")) s = "260" + s.slice(1);
  else if (s.startsWith("9") && s.length === 9) s = "260" + s;
  else if (s.length === 9) s = "260" + s;
  return s;
}

export type LencoProvider = "airtel" | "mtn" | "zamtel";
export function providerFromPhone(phone: string): LencoProvider {
  const p = normalizeZmPhone(phone);
  // MTN: 096/076, Airtel: 097/077, Zamtel: 095/075
  const prefix = p.slice(3, 6);
  if (["096", "076"].includes(prefix)) return "mtn";
  if (["097", "077"].includes(prefix)) return "airtel";
  if (["095", "075"].includes(prefix)) return "zamtel";
  return "mtn";
}

function headers(env?: LencoEnv): HeadersInit {
  return {
    accept: "application/json",
    "Content-Type": "application/json",
    Authorization: `Bearer ${lencoApiKey(env)}`,
  };
}

function detailOf(raw: string, status: number): string {
  const text = raw.trim();
  if (text) return text.slice(0, 500);
  if (status === 401 || status === 403) return `Lenco HTTP ${status} (check LENCO_API_KEY / account access)`;
  return `Lenco HTTP ${status}`;
}

async function fetchJson(url: string, init: RequestInit): Promise<{ res: Response; raw: string; data: any }> {
  const res = await fetch(url, init);
  const raw = await res.text().catch(() => "");
  let data: any = null;
  try { data = JSON.parse(raw); } catch { /* retain raw */ }
  return { res, raw, data };
}

/** Mobile-money collection. Lenco deducts its fee from merchant settlement;
 *  `bearer: merchant` keeps the customer's authorised amount exact. */
export async function lencoCollect(
  env: LencoEnv | undefined,
  phoneRaw: string,
  amountZmw: number,
  reference: string,
  note: string,
): Promise<LencoInitResult> {
  if (!lencoConfigured(env)) {
    return { ok: false, gateway: "lenco", status: 503, raw: "Lenco is not configured (API key/account/base URL missing)." };
  }
  const phone = normalizeZmPhone(phoneRaw);
  const operator = providerFromPhone(phone);
  try {
    const { res, raw, data } = await fetchJson(`${lencoBase(env)}/collections/mobile-money`, {
      method: "POST",
      headers: headers(env),
      body: JSON.stringify({
        amount: amountZmw,
        reference,
        phone,
        operator,
        country: "zm",
        currency: "ZMW",
        bearer: "merchant",
      }),
      signal: AbortSignal.timeout(15000),
    });
    const ok = res.ok && data?.status !== false;
    return {
      ok,
      gateway: "lenco",
      reference: data?.data?.reference ? String(data.data.reference) : reference,
      lencoReference: data?.data?.lencoReference ? String(data.data.lencoReference) : undefined,
      status: res.status,
      raw: ok ? raw : detailOf(raw, res.status),
    };
  } catch (e: any) {
    return { ok: false, gateway: "lenco", status: 502, raw: String(e?.message ?? e).slice(0, 500) };
  }
}

/** Mobile-money transfer/payout from the configured Lenco account. */
export async function lencoTransfer(
  env: LencoEnv | undefined,
  phoneRaw: string,
  amountZmw: number,
  reference: string,
  note: string,
): Promise<LencoInitResult> {
  if (!lencoConfigured(env)) {
    return { ok: false, gateway: "lenco", status: 503, raw: "Lenco is not configured (API key/account/base URL missing)." };
  }
  const phone = normalizeZmPhone(phoneRaw);
  const operator = providerFromPhone(phone);
  try {
    const { res, raw, data } = await fetchJson(`${lencoBase(env)}/transfers/mobile-money`, {
      method: "POST",
      headers: headers(env),
      body: JSON.stringify({
        accountId: lencoAccountId(env),
        amount: amountZmw,
        reference,
        phone,
        operator,
        country: "zm",
        currency: "ZMW",
        narration: sanitizeNarration(note).slice(0, 100),
      }),
      signal: AbortSignal.timeout(15000),
    });
    const ok = res.ok && data?.status !== false;
    return {
      ok,
      gateway: "lenco",
      reference: data?.data?.reference ? String(data.data.reference) : reference,
      lencoReference: data?.data?.lencoReference ? String(data.data.lencoReference) : undefined,
      status: res.status,
      raw: ok ? raw : detailOf(raw, res.status),
    };
  } catch (e: any) {
    return { ok: false, gateway: "lenco", status: 502, raw: String(e?.message ?? e).slice(0, 500) };
  }
}

function mapStatus(raw: unknown): LencoStatus["status"] {
  const s = String(raw ?? "").toLowerCase();
  if (["success", "successful", "paid", "settled", "completed"].includes(s)) return "success";
  if (["failed", "rejected", "cancelled", "declined", "error"].includes(s)) return "failed";
  return "pending"; // pending / pay-offline / unknown => never settle on uncertainty
}

export async function lencoCollectionStatus(env: LencoEnv | undefined, reference: string): Promise<LencoStatus> {
  if (!lencoConfigured(env)) return { status: "pending" };
  try {
    const { res, data } = await fetchJson(
      `${lencoBase(env)}/collections/status/${encodeURIComponent(reference)}`,
      { headers: { accept: "application/json", Authorization: `Bearer ${lencoApiKey(env)}` }, signal: AbortSignal.timeout(8000) },
    );
    if (!res.ok) return { status: "pending" };
    const row = data?.data ?? {};
    return {
      status: mapStatus(row.status),
      reason: typeof row.reasonForFailure === "string" && row.reasonForFailure.trim()
        ? row.reasonForFailure.trim().slice(0, 200) : undefined,
      fee: Number.isFinite(Number(row.fee)) ? Number(row.fee) : undefined,
    };
  } catch { return { status: "pending" }; }
}

export async function lencoTransferStatus(env: LencoEnv | undefined, reference: string): Promise<LencoStatus> {
  if (!lencoConfigured(env)) return { status: "pending" };
  try {
    const { res, data } = await fetchJson(
      `${lencoBase(env)}/transfers/status/${encodeURIComponent(reference)}`,
      { headers: { accept: "application/json", Authorization: `Bearer ${lencoApiKey(env)}` }, signal: AbortSignal.timeout(8000) },
    );
    if (!res.ok) return { status: "pending" };
    const row = data?.data ?? {};
    return {
      status: mapStatus(row.status),
      reason: typeof row.reasonForFailure === "string" && row.reasonForFailure.trim()
        ? row.reasonForFailure.trim().slice(0, 200) : undefined,
      fee: Number.isFinite(Number(row.fee)) ? Number(row.fee) : undefined,
    };
  } catch { return { status: "pending" }; }
}

/** Lenco signs the RAW request body with HMAC-SHA512 using SHA256(API token). */
export async function verifyLencoWebhook(env: LencoEnv | undefined, rawBody: string, signature: string): Promise<boolean> {
  const key = envGet(env, "LENCO_WEBHOOK_KEY");
  const token = lencoApiKey(env);
  if ((!key && !token) || !signature) return false;
  const enc = new TextEncoder();
  let webhookKey = key;
  if (!webhookKey) {
    const digest = await crypto.subtle.digest("SHA-256", enc.encode(token));
    webhookKey = Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, "0")).join("");
  }
  const cryptoKey = await crypto.subtle.importKey(
    "raw", enc.encode(webhookKey), { name: "HMAC", hash: "SHA-512" }, false, ["sign"],
  );
  const expected = Array.from(new Uint8Array(await crypto.subtle.sign("HMAC", cryptoKey, enc.encode(rawBody))))
    .map((b) => b.toString(16).padStart(2, "0")).join("");
  if (expected.length !== signature.length) return false;
  let diff = 0;
  for (let i = 0; i < expected.length; i++) diff |= expected.charCodeAt(i) ^ signature.charCodeAt(i);
  return diff === 0;
}

export async function lencoAccounts(env?: LencoEnv): Promise<any> {
  const res = await fetch(`${lencoBase(env)}/accounts`, {
    headers: { accept: "application/json", Authorization: `Bearer ${lencoApiKey(env)}` },
    signal: AbortSignal.timeout(8000),
  });
  const raw = await res.text().catch(() => "");
  if (!res.ok) throw new Error(detailOf(raw, res.status));
  return JSON.parse(raw);
}

export async function lencoBalance(env?: LencoEnv): Promise<any> {
  const id = lencoAccountId(env);
  const res = await fetch(`${lencoBase(env)}/accounts/${encodeURIComponent(id)}/balance`, {
    headers: { accept: "application/json", Authorization: `Bearer ${lencoApiKey(env)}` },
    signal: AbortSignal.timeout(8000),
  });
  const raw = await res.text().catch(() => "");
  if (!res.ok) throw new Error(detailOf(raw, res.status));
  return JSON.parse(raw);
}
