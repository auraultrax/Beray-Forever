import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

async function rateKey(secret: string, value: string): Promise<string> {
  const bytes = new TextEncoder().encode(secret + ":" + value);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

async function consumeLimit(admin: any, secret: string, value: string, max: number, windowSeconds: number) {
  const key_hash = await rateKey(secret, value);
  return await admin.rpc("aurax_consume_rate_limit", {
    p_key_hash: key_hash,
    p_max_attempts: max,
    p_window_seconds: windowSeconds,
  });
}


function decodeBase64Url(value: string): Uint8Array {
  const normalized = value.replace(/-/g, "+").replace(/_/g, "/");
  const padded = normalized + "=".repeat((4 - normalized.length % 4) % 4);
  const raw = atob(padded);
  return Uint8Array.from(raw, (char) => char.charCodeAt(0));
}
function encodeBase64Url(value: Uint8Array): string {
  let binary = "";
  for (const byte of value) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}
async function validateVapidKeyPair(publicValue: string, privateValue: string): Promise<boolean> {
  try {
    const publicBytes = decodeBase64Url(publicValue);
    const privateBytes = decodeBase64Url(privateValue);
    if (publicBytes.length !== 65 || publicBytes[0] !== 4 || privateBytes.length !== 32) return false;
    const x = encodeBase64Url(publicBytes.slice(1, 33));
    const y = encodeBase64Url(publicBytes.slice(33, 65));
    const d = encodeBase64Url(privateBytes);
    const algorithm = { name: "ECDSA", namedCurve: "P-256" };
    const privateKey = await crypto.subtle.importKey(
      "jwk", { kty: "EC", crv: "P-256", x, y, d, ext: true, key_ops: ["sign"] },
      algorithm, false, ["sign"],
    );
    const publicKey = await crypto.subtle.importKey(
      "jwk", { kty: "EC", crv: "P-256", x, y, ext: true, key_ops: ["verify"] },
      algorithm, false, ["verify"],
    );
    const sample = new TextEncoder().encode("LIBERTAG VAPID keypair validation");
    const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, privateKey, sample);
    return await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, publicKey, signature, sample);
  } catch (error) {
    console.warn("VAPID keypair validation error:", (error as Error)?.message || "invalid key format");
    return false;
  }
}

function constantTimeEqual(left: string, right: string): boolean {
  if (!left || !right || left.length !== right.length) return false;
  let diff = 0;
  for (let i = 0; i < left.length; i++) diff |= left.charCodeAt(i) ^ right.charCodeAt(i);
  return diff === 0;
}

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), {
  status,
  headers: { ...corsHeaders, "Content-Type": "application/json; charset=utf-8" },
});

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Yalnızca POST desteklenir." }, 405);

  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY") || Deno.env.get("SUPABASE_PUBLISHABLE_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) return json({ error: "Supabase Edge Function ortam değişkenleri eksik." }, 500);

  const admin = createClient(url, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // VAPID ve dahili webhook anahtarları yalnızca Supabase Vault'tan, service_role
  // yetkisiyle alınır. Bu değerler tarayıcıya veya GitHub deposuna yazılmaz.
  const { data: runtimeSecrets, error: runtimeError } = await admin.rpc("aurax_get_push_runtime_secrets");
  if (runtimeError || !runtimeSecrets || typeof runtimeSecrets !== "object") {
    console.error("Push Vault secrets could not be loaded:", runtimeError?.message || "empty result");
    return json({ error: "Web Push sunucu anahtarları okunamadı." }, 503);
  }

  const vapidPublic = String(runtimeSecrets.libertag_web_push_vapid_public || "");
  const vapidPrivate = String(runtimeSecrets.libertag_web_push_vapid_private || "");
  const vapidSubject = String(runtimeSecrets.libertag_web_push_vapid_subject || "mailto:xauraultra@gmail.com");
  const expectedWebhookSecret = String(runtimeSecrets.libertag_push_webhook_secret || "");
  if (!vapidPublic || !vapidPrivate || !expectedWebhookSecret) {
    return json({ error: "Web Push veya dahili bildirim anahtarları eksik." }, 503);
  }
  const vapidPairMatches = await validateVapidKeyPair(vapidPublic, vapidPrivate);
  console.info("LIBERTAG VAPID keypair validation:", vapidPairMatches);
  if (!vapidPairMatches) {
    return json({ error: "VAPID açık ve özel anahtarları eşleşmiyor." }, 503);
  }

  // İki güvenli çağrı yolu vardır:
  // 1) Uygulama oturumu: kullanıcı JWT'si doğrulanır ve yalnızca kendi bildirimi gönderilebilir.
  // 2) Veritabanı tetikleyicisi: Vault'taki 256-bit gizli başlık doğrulanır; istemciye açılmaz.
  const suppliedWebhookSecret = req.headers.get("x-libertag-push-secret") || "";
  const webhookMode = constantTimeEqual(suppliedWebhookSecret, expectedWebhookSecret);

  let callerUserId = "";
  let callerUsername = "";
  if (!webhookMode) {
    const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
    if (!token) return json({ error: "Giriş oturumu veya dahili webhook doğrulaması gerekli." }, 401);
    if (!anonKey) return json({ error: "Supabase istemci anahtarı bulunamadı." }, 500);

    const caller = createClient(url, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { headers: { Authorization: `Bearer ${token}` } },
    });
    const { data: authData, error: authError } = await caller.auth.getUser(token);
    if (authError || !authData?.user) return json({ error: "Oturum doğrulanamadı." }, 401);

    callerUserId = authData.user.id;
    const { data: link, error: linkError } = await admin.from("account_links")
      .select("data").eq("id", callerUserId).maybeSingle();
    if (linkError) return json({ error: "Kullanıcı hesabı doğrulanamadı." }, 500);
    callerUsername = String(link?.data?.username || "").trim();
    if (!callerUsername) return json({ error: "LIBERTAG hesabı bulunamadı." }, 403);
  }

  let payload: { notificationId?: unknown; record?: { id?: unknown } } = {};
  try {
    payload = await req.json();
  } catch {
    return json({ error: "Geçersiz istek gövdesi." }, 400);
  }
  const notificationId = String(payload.notificationId || payload.record?.id || "").trim();
  if (!notificationId) return json({ error: "notificationId zorunlu." }, 400);

  try {
    const { data: row, error: notificationError } = await admin.from("notifications")
      .select("id,data").eq("id", notificationId).maybeSingle();
    if (notificationError) throw notificationError;
    if (!row?.data) return json({ error: "Bildirim bulunamadı." }, 404);

    const notification = row.data as Record<string, unknown>;
    const sender = String(notification.from || "").trim();
    const recipient = String(notification.to || "").trim();

    if (!recipient || !sender || recipient === sender) {
      return json({ ok: true, sent: 0, reason: "self-notification" });
    }
    if (!webhookMode && sender !== callerUsername) {
      return json({ error: "Bu bildirimi gönderme yetkiniz yok." }, 403);
    }

    const ip = (req.headers.get("cf-connecting-ip") || req.headers.get("x-forwarded-for") || (webhookMode ? "database-webhook" : "unknown"))
      .split(",")[0].trim().slice(0, 100);
    const ipLimit = await consumeLimit(admin, serviceKey, "push-notify:ip:" + ip, webhookMode ? 5000 : 300, 300);
    const senderLimit = await consumeLimit(
      admin,
      serviceKey,
      "push-notify:sender:" + (webhookMode ? sender : callerUserId),
      webhookMode ? 300 : 120,
      300,
    );
    if (ipLimit.error || senderLimit.error) {
      return json({ error: "Bildirim güvenlik kontrolü kullanılamıyor." }, 503);
    }
    if (ipLimit.data?.allowed !== true || senderLimit.data?.allowed !== true) {
      return json({ error: "Çok fazla bildirim isteği. 5 dakika sonra tekrar deneyin." }, 429);
    }

    const { data: tokenRows, error: tokenError } = await admin.from("push_tokens")
      .select("id,data").eq("data->>username", recipient).limit(500);
    if (tokenError) throw tokenError;
    const subs = (tokenRows || []).filter((r) =>
      r.data?.subscription?.endpoint &&
      r.data?.subscription?.keys?.p256dh &&
      r.data?.subscription?.keys?.auth
    );
    if (!subs.length) return json({ ok: true, sent: 0, reason: "no-subscriptions" });

    webpush.setVapidDetails(vapidSubject, vapidPublic, vapidPrivate);
    const payloadText = JSON.stringify({
      title: String(notification.title || (
        ["room_private", "roommsg", "room_reply"].includes(String(notification.type || ""))
          ? "Yeni mesaj"
          : "LIBERTAG bildirimi"
      )),
      body: String(notification.text || "Yeni bildirimin var.").slice(0, 220),
      tag: `libertag-${notificationId}`,
      url: "./",
      roomId: notification.roomId || null,
      postId: notification.postId || null,
      notificationId,
    });

    let sent = 0;
    let failed = 0;
    const staleIds: string[] = [];
    const invalidIds: string[] = [];
    const failureStatuses: Record<string, number> = {};
    const failureReasons: Record<string, string> = {};
    await Promise.all(subs.map(async (subscriptionRow) => {
      try {
        await webpush.sendNotification(subscriptionRow.data.subscription, payloadText, { TTL: 60 * 60 * 24 });
        sent += 1;
      } catch (err) {
        failed += 1;
        const statusCode = Number((err as { statusCode?: number })?.statusCode || 0);
        const statusKey = String(statusCode || "unknown");
        failureStatuses[statusKey] = (failureStatuses[statusKey] || 0) + 1;
        const rawBody = String((err as { body?: unknown })?.body || (err as Error)?.message || "unknown");
        const safeBody = rawBody.replace(/https?:\/\/[^\s"'<>]+/gi, "[push endpoint]").slice(0, 180);
        failureReasons[statusKey] = safeBody;
        if (statusCode === 404 || statusCode === 410) {
          staleIds.push(String(subscriptionRow.id));
        } else if ([400, 401, 403].includes(statusCode)) {
          // Push servisinin anahtar/abonelik doğrulamasını geçemeyen endpoint'i tekrar deneme;
          // kullanıcı uygulamayı açtığında güncel VAPID anahtarıyla yeniden kaydolur.
          invalidIds.push(String(subscriptionRow.id));
        } else {
          console.warn("Web Push provider response:", statusCode, safeBody);
        }
      }
    }));

    if (staleIds.length) await admin.from("push_tokens").delete().in("id", staleIds);
    if (invalidIds.length) await admin.from("push_tokens").delete().in("id", invalidIds);
    return json({
      ok: true, sent, failed,
      removedExpired: staleIds.length,
      removedInvalid: invalidIds.length,
      failureStatuses, failureReasons,
    });
  } catch (error) {
    console.error("push-notify failed", error);
    return json({ error: error instanceof Error ? error.message : "Push bildirimi gönderilemedi." }, 500);
  }
});
