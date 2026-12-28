const http = require("http");
const crypto = require("crypto");
const http2 = require("http2");
const path = require("path");
const fs = require("fs");
const nodemailer = require("nodemailer");
const { WebSocketServer } = require("ws");
const { Pool } = require("pg");

const PORT = process.env.PORT || 8080;
const JWT_SECRET = process.env.JWT_SECRET || crypto.randomBytes(32).toString("hex");
const pool = new Pool({ connectionString: process.env.DATABASE_URL });
const clients = new Map(); // username -> Set<WebSocket>
const emailCodes = new Map(); // email -> { code, expiresAt }
const codeRateLimit = new Map(); // email -> lastSentMs
const failures = new Map(); // key -> { count, resetAt }
const MAX_BODY = 15 * 1024 * 1024;
const OWNER = "pulse_creator";

// Counts failed attempts. TRUST_PROXY is the address of our own reverse proxy: only it may name the real client
function clientIp(req) {
  const peer = String(req.socket.remoteAddress || "unknown").replace(/^::ffff:/, "");
  const viaProxy = !!process.env.TRUST_PROXY && peer === process.env.TRUST_PROXY;
  return (viaProxy && String(req.headers["x-forwarded-for"] || "").split(",").pop().trim()) || peer;
}
function isBlocked(key, max) {
  const f = failures.get(key);
  return !!f && f.resetAt > Date.now() && f.count >= max;
}
function addFailure(key, windowMs = 5 * 60_000) {
  const f = failures.get(key);
  if (f && f.resetAt > Date.now()) f.count += 1;
  else failures.set(key, { count: 1, resetAt: Date.now() + windowMs });
}
setInterval(() => {
  const now = Date.now();
  for (const [k, f] of failures) if (f.resetAt < now) failures.delete(k);
  for (const [k, c] of emailCodes) if (c.expiresAt < now) emailCodes.delete(k);
  for (const [k, t] of codeRateLimit) if (now - t > 60_000) codeRateLimit.delete(k);
}, 60_000).unref();

const mailer = process.env.SMTP_USER && process.env.SMTP_PASS
  ? nodemailer.createTransport({
      host: process.env.SMTP_HOST || "smtp.yandex.ru",
      port: Number(process.env.SMTP_PORT || 465),
      secure: true,
      auth: { user: process.env.SMTP_USER, pass: process.env.SMTP_PASS }
    })
  : null;

// --- Crypto Helpers (scrypt password hashing + HMAC-SHA256 JWT) ---
function hashPassword(password) {
  const salt = crypto.randomBytes(16).toString("hex");
  const derived = crypto.scryptSync(password, salt, 64).toString("hex");
  return `${salt}:${derived}`;
}

function verifyPassword(password, stored) {
  const [salt, key] = (stored || "").split(":");
  if (!salt || !key) return false;
  const derived = crypto.scryptSync(password, salt, 64);
  const expected = Buffer.from(key, "hex");
  return expected.length === derived.length && crypto.timingSafeEqual(expected, derived);
}

function signToken(payload) {
  const header = Buffer.from(JSON.stringify({ alg: "HS256", typ: "JWT" })).toString("base64url");
  const body = Buffer.from(JSON.stringify({ ...payload, iat: Date.now() })).toString("base64url");
  const sig = crypto.createHmac("sha256", JWT_SECRET).update(`${header}.${body}`).digest("base64url");
  return `${header}.${body}.${sig}`;
}

function verifyToken(token) {
  try {
    const [header, body, sig] = (token || "").split(".");
    if (!header || !body || !sig) return null;
    const expected = crypto.createHmac("sha256", JWT_SECRET).update(`${header}.${body}`).digest("base64url");
    const a = Buffer.from(sig), b = Buffer.from(expected);
    if (a.length !== b.length || !crypto.timingSafeEqual(a, b)) return null;
    return JSON.parse(Buffer.from(body, "base64url").toString("utf8"));
  } catch {
    return null;
  }
}

class HttpError extends Error {
  constructor(status, message) { super(message); this.status = status; }
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on("data", (chunk) => {
      size += chunk.length;
      if (size > MAX_BODY) {
        req.pause();
        return reject(new HttpError(413, "Слишком большой запрос"));
      }
      chunks.push(chunk);
    });
    req.on("error", reject);
    req.on("end", () => {
      try {
        const body = size ? JSON.parse(Buffer.concat(chunks).toString("utf8")) : {};
        if (!body || typeof body !== "object" || Array.isArray(body)) throw new Error();
        resolve(body);
      } catch {
        reject(new HttpError(400, "Некорректный запрос"));
      }
    });
  });
}

// --- Message queue: stored first, removed only when the recipient confirms ---
const cleanName = (v) => String(v || "").trim().replace(/^@/, "").toLowerCase();
const userHash = (u) => crypto.createHmac("sha256", JWT_SECRET).update(u).digest("hex").slice(0, 24);
const queueKey = crypto.createHash("sha256").update(JWT_SECRET).digest();

function sealSender(name) {
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv("aes-256-gcm", queueKey, iv);
  const enc = Buffer.concat([cipher.update(name, "utf8"), cipher.final()]);
  return `ENC:${iv.toString("base64")}.${enc.toString("base64")}.${cipher.getAuthTag().toString("base64")}`;
}

function openSender(value) {
  if (!value.startsWith("ENC:")) return value;
  try {
    const [iv, enc, tag] = value.slice(4).split(".").map((p) => Buffer.from(p, "base64"));
    const decipher = crypto.createDecipheriv("aes-256-gcm", queueKey, iv);
    decipher.setAuthTag(tag);
    return Buffer.concat([decipher.update(enc), decipher.final()]).toString("utf8");
  } catch {
    return "";
  }
}

// The token proves the account id; the username always comes from the database,
// so a token issued before a rename can never act as the old username.
async function loadSession(token) {
  const t = verifyToken(token);
  if (!t || !t.id) return null;
  const q = await pool.query("SELECT id, username, email FROM users WHERE id = $1", [String(t.id)]);
  return q.rows[0] || null;
}

async function resolveUser(name) {
  const alias = await pool.query("SELECT owner_username FROM user_aliases WHERE alias = $1", [name]);
  const real = alias.rows.length > 0 ? alias.rows[0].owner_username : name;
  const q = await pool.query("SELECT username FROM users WHERE username = $1", [real]);
  return q.rows.length > 0 ? real : null;
}

function liveSockets(username) {
  return [...(clients.get(username) || [])].filter((ws) => ws.readyState === 1);
}

function pushMessages(ws, rows) {
  if (rows.length === 0 || ws.readyState !== 1) return;
  for (const m of rows) ws.send(JSON.stringify({ type: "msg", id: m.id, from: m.from, payload: m.payload }));
  if (!ws.wantsAck) {
    // Old apps cannot confirm. A pong for a ping sent after the messages proves they arrived.
    const tag = crypto.randomBytes(8).toString("hex");
    ws.pendingPongs.set(tag, rows.map((m) => m.id));
    ws.ping(tag);
  }
}

// --- Videos and files: 1 MB pieces, encrypted on the phone with a one-time key the server never sees ---
const FILES_DIR = process.env.FILES_DIR || "/data/files";
const MAX_PIECE = 1024 * 1024 + 28; // plus nonce and tag
const MAX_PIECES = 100;
const USER_QUOTA = Number(process.env.FILES_USER_QUOTA || 1024 ** 3);
const MIN_FREE = Number(process.env.FILES_MIN_FREE || 3 * 1024 ** 3); // the database must never run out of space

function readPiece(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on("data", (c) => {
      size += c.length;
      if (size > MAX_PIECE) {
        req.pause();
        return reject(new HttpError(413, "Слишком большой файл"));
      }
      chunks.push(c);
    });
    req.on("error", reject);
    req.on("aborted", () => reject(new HttpError(400, "Соединение прервано")));
    req.on("end", () => resolve(Buffer.concat(chunks)));
  });
}

async function handleFile(req, res, session, id, index) {
  const dir = path.join(FILES_DIR, id);
  if (req.method === "DELETE" && index === undefined) {
    // The id is random and travels only inside the encrypted message, so whoever knows it took part in the chat
    await pool.query("DELETE FROM files WHERE id = $1", [id]);
    await fs.promises.rm(dir, { recursive: true, force: true });
    return sendJson(res, 200, { ok: true });
  }
  if (index === undefined || index >= MAX_PIECES) return sendJson(res, 400, { error: "Bad request" });
  const piece = path.join(dir, String(index));
  if (req.method === "GET") {
    let data;
    try {
      data = await fs.promises.readFile(piece);
    } catch (e) {
      if (e.code === "ENOENT") return sendJson(res, 404, { error: "Файл больше не хранится" });
      throw e;
    }
    res.writeHead(200, { "Content-Type": "application/octet-stream", "Content-Length": data.length, "Cache-Control": "no-store" });
    return res.end(data);
  }
  if (req.method !== "PUT") return sendJson(res, 405, { error: "Bad request" });
  const data = await readPiece(req);
  if (data.length < 28) return sendJson(res, 400, { error: "Bad request" });
  const disk = await fs.promises.statfs(FILES_DIR);
  if (disk.bavail * disk.bsize < MIN_FREE) return sendJson(res, 507, { error: "На сервере закончилось место" });
  const used = await pool.query("SELECT COALESCE(SUM(size), 0)::BIGINT AS n FROM files WHERE owner = $1", [session.id]);
  if (Number(used.rows[0].n) + data.length > USER_QUOTA) return sendJson(res, 413, { error: "Слишком много файлов ждут получателей. Попробуй позже" });
  await pool.query("INSERT INTO files (id, owner) VALUES ($1, $2) ON CONFLICT (id) DO NOTHING", [id, session.id]);
  const mine = await pool.query("SELECT 1 FROM files WHERE id = $1 AND owner = $2", [id, session.id]);
  if (mine.rows.length === 0) return sendJson(res, 403, { error: "Forbidden" });
  await fs.promises.mkdir(dir, { recursive: true });
  const before = await fs.promises.stat(piece).then((f) => f.size, () => 0); // a repeated piece replaces the old one
  const temp = `${piece}.${crypto.randomBytes(4).toString("hex")}`;
  await fs.promises.writeFile(temp, data);
  await fs.promises.rename(temp, piece);
  await pool.query("UPDATE files SET size = size + $2 WHERE id = $1", [id, data.length - before]);
  return sendJson(res, 200, { ok: true });
}

// Kept a day longer than messages, so a file never disappears before the message about it
async function dropOldFiles() {
  const days = Number(process.env.UNDELIVERED_DAYS || 7) + Number(process.env.FILES_EXTRA_DAYS || 1);
  await pool.query("DELETE FROM files WHERE created_at < NOW() - make_interval(secs => $1)", [days * 86400]);
  const known = new Set((await pool.query("SELECT id FROM files")).rows.map((f) => f.id));
  for (const name of await fs.promises.readdir(FILES_DIR)) {
    if (known.has(name) || !/^[0-9a-f-]{36}$/.test(name)) continue;
    await fs.promises.rm(path.join(FILES_DIR, name), { recursive: true, force: true });
  }
}

// --- Push to iPhones through Apple. Apple sees only "Новое сообщение": no text and no sender. ---
// Every signing team needs its own key, stored as <TEAM>_<KEY ID>.p8
const APNS_DIR = process.env.APNS_DIR || "/run/apns";
const apnsKeys = new Map();
try {
  for (const f of fs.readdirSync(APNS_DIR)) {
    const m = f.match(/^([A-Z0-9]{10})_([A-Z0-9]{10})\.p8$/);
    if (m) apnsKeys.set(m[1], { id: m[2], key: crypto.createPrivateKey(fs.readFileSync(path.join(APNS_DIR, f))) });
  }
} catch (e) {
  if (e.code !== "ENOENT") console.error("Push keys:", e.message);
}
const apnsSessions = new Map();

function apnsToken(team) {
  const k = apnsKeys.get(team);
  const now = Math.floor(Date.now() / 1000);
  if (!k.jwt || now - k.at > 2400) { // Apple wants a token between 20 and 60 minutes old
    const part = (o) => Buffer.from(JSON.stringify(o)).toString("base64url");
    const data = `${part({ alg: "ES256", kid: k.id })}.${part({ iss: team, iat: now })}`;
    k.jwt = `${data}.${crypto.sign("sha256", Buffer.from(data), { key: k.key, dsaEncoding: "ieee-p1363" }).toString("base64url")}`;
    k.at = now;
  }
  return k.jwt;
}

function apnsSession(host) {
  let s = apnsSessions.get(host);
  if (!s || s.closed || s.destroyed) {
    s = http2.connect(host);
    const drop = () => { if (apnsSessions.get(host) === s) apnsSessions.delete(host); };
    s.on("error", (e) => { console.error("Push connection:", e.code || e.message); drop(); });
    s.on("goaway", drop);
    s.on("close", drop);
    s.setTimeout(10 * 60_000, () => s.close());
    s.unref();
    apnsSessions.set(host, s);
  }
  return s;
}

function pushOne(d) {
  return new Promise((resolve) => {
    const host = process.env.APNS_HOST || (d.sandbox ? "https://api.sandbox.push.apple.com" : "https://api.push.apple.com");
    let status = 0, text = "";
    const req = apnsSession(host).request({
      ":method": "POST", ":path": `/3/device/${d.token}`, authorization: `bearer ${apnsToken(d.team)}`,
      "apns-topic": d.topic, "apns-push-type": "alert", "apns-priority": "10", "apns-collapse-id": "message",
      "apns-expiration": String(Math.floor(Date.now() / 1000) + 86400)
    });
    req.setTimeout(10_000, () => req.close());
    req.on("response", (h) => { status = h[":status"]; });
    req.on("data", (c) => { text += c; });
    req.on("error", () => {});
    req.on("close", async () => {
      try {
        if (status === 410 || (status === 400 && text.includes("BadDeviceToken"))) {
          await pool.query("DELETE FROM push_tokens WHERE token = $1", [d.token]);
        } else if (status !== 200) console.error("Push refused:", status, text.slice(0, 100));
      } catch (e) {
        console.error("Push cleanup:", e.message);
      }
      resolve();
    });
    req.end(JSON.stringify({ aps: { alert: { title: "Pulse", body: "Новое сообщение" }, sound: "default", "content-available": 1 } }));
  });
}

// Waits a moment first: if the app is open it confirms the message and no push is needed
function pushLater(id, username) {
  if (apnsKeys.size === 0) return;
  setTimeout(async () => {
    try {
      const waiting = await pool.query("SELECT 1 FROM messages WHERE id = $1", [id]);
      if (waiting.rows.length === 0) return;
      const q = await pool.query(
        "SELECT p.token, p.topic, p.team, p.sandbox FROM push_tokens p JOIN users u ON u.id = p.user_id WHERE u.username = $1", [username]
      );
      await Promise.all(q.rows.filter((d) => apnsKeys.has(d.team)).map(pushOne));
    } catch (e) {
      console.error("Push error:", e.message);
    }
  }, Number(process.env.PUSH_DELAY_MS || 4000)).unref();
}

async function sendMessage(fromUser, body) {
  const target = cleanName(body.to);
  const payload = typeof body.payload === "string" ? body.payload : "";
  const id = body.id === undefined ? crypto.randomUUID() : body.id;
  if (!target || !payload || payload.includes("\0")) throw new HttpError(400, "Missing to or payload");
  if (typeof id !== "string" || !/^[\w-]{1,80}$/.test(id)) throw new HttpError(400, "Некорректный id");
  const realTarget = await resolveUser(target);
  if (!realTarget) throw new HttpError(404, "Пользователь не найден");
  const stored = await pool.query(
    "INSERT INTO messages (id, from_user, to_user, payload, delivered) VALUES ($1, $2, $3, $4, FALSE) ON CONFLICT DO NOTHING",
    [id, sealSender(fromUser), userHash(realTarget), payload]
  );
  for (const ws of liveSockets(realTarget)) pushMessages(ws, [{ id, from: fromUser, payload }]);
  // Edits, reactions and "read" marks travel the same way, so new apps say what deserves a push
  if (stored.rowCount === 1 && (body.notify === 1 || /^E2E(_VOICE|_PHOTO)?:/.test(payload))) pushLater(id, realTarget);
  return id;
}

async function pendingFor(username) {
  const q = await pool.query(
    "SELECT id, from_user, payload FROM messages WHERE to_user = ANY($1) ORDER BY created_at ASC",
    [[userHash(username), username]]
  );
  return q.rows.map((row) => ({ id: row.id, from: openSender(row.from_user), payload: row.payload }));
}

async function confirmDelivery(username, ids) {
  const clean = (Array.isArray(ids) ? ids : []).filter((i) => typeof i === "string" && !i.includes("\0")).slice(0, 1000);
  if (clean.length === 0) return;
  const q = await pool.query(
    "DELETE FROM messages WHERE id = ANY($1) AND to_user = ANY($2) RETURNING id, from_user",
    [clean, [userHash(username), username]]
  );
  for (const row of q.rows) {
    const sender = openSender(row.from_user);
    if (!sender) continue;
    const sockets = liveSockets(sender);
    if (sockets.length > 0) {
      for (const ws of sockets) ws.send(JSON.stringify({ type: "ack", id: row.id, delivered: true }));
    } else {
      await pool.query("INSERT INTO receipts (id, to_user) VALUES ($1, $2) ON CONFLICT (id) DO UPDATE SET failed = FALSE", [row.id, userHash(sender)]);
    }
  }
}

// --- Messages nobody picked up are removed, and their sender is told ---
const KEEP_DAYS = Number(process.env.UNDELIVERED_DAYS || 7);

async function dropUndelivered() {
  const q = await pool.query(
    "DELETE FROM messages WHERE created_at < NOW() - make_interval(secs => $1) RETURNING id, from_user",
    [KEEP_DAYS * 86400]
  );
  for (const row of q.rows) {
    const sender = openSender(row.from_user);
    if (!sender) continue;
    // Apps before 6.1 ignore this event, so for them the note waits until the sender updates
    const sockets = liveSockets(sender).filter((ws) => ws.wantsFail);
    if (sockets.length > 0) {
      for (const ws of sockets) ws.send(JSON.stringify({ type: "ack", id: row.id, delivered: false, failed: true }));
    } else {
      await pool.query("INSERT INTO receipts (id, to_user, failed) VALUES ($1, $2, TRUE) ON CONFLICT (id) DO UPDATE SET failed = TRUE", [row.id, userHash(sender)]);
    }
  }
  await pool.query("DELETE FROM receipts WHERE created_at < NOW() - INTERVAL '30 days'");
  if (q.rows.length > 0) console.log(`Removed ${q.rows.length} undelivered messages`);
}
const sweep = async () => {
  await dropUndelivered().catch((e) => console.error("Cleanup error:", e.message));
  await dropOldFiles().catch((e) => console.error("Files cleanup error:", e.message));
};

function sendJson(res, status, obj) {
  res.writeHead(status, { "Content-Type": "application/json" });
  res.end(JSON.stringify(obj));
}

async function initDB() {
  await pool.query(`
    CREATE TABLE IF NOT EXISTS users (
      id TEXT PRIMARY KEY,
      email TEXT UNIQUE NOT NULL,
      username TEXT UNIQUE NOT NULL,
      password_hash TEXT NOT NULL,
      public_key TEXT DEFAULT '',
      display_name TEXT DEFAULT '',
      bio TEXT DEFAULT '',
      avatar TEXT DEFAULT '⚡️',
      verified BOOLEAN DEFAULT FALSE,
      last_seen BIGINT DEFAULT 0,
      avatar_photo TEXT DEFAULT '',
      created_at TIMESTAMPTZ DEFAULT NOW()
    );
    ALTER TABLE users ADD COLUMN IF NOT EXISTS last_seen BIGINT DEFAULT 0;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS avatar_photo TEXT DEFAULT '';
    CREATE TABLE IF NOT EXISTS user_aliases (
      alias TEXT PRIMARY KEY,
      owner_username TEXT NOT NULL
    );
    INSERT INTO user_aliases (alias, owner_username) VALUES
      ('pulse', 'pulse_creator'),
      ('creator', 'pulse_creator'),
      ('admin', 'pulse_creator'),
      ('support', 'pulse_creator'),
      ('official', 'pulse_creator'),
      ('dev', 'pulse_creator'),
      ('owner', 'pulse_creator')
    ON CONFLICT (alias) DO NOTHING;
    CREATE TABLE IF NOT EXISTS backups (
      user_id TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
      encrypted_blob TEXT NOT NULL,
      updated_at TIMESTAMPTZ DEFAULT NOW()
    );
    ALTER TABLE users ADD COLUMN IF NOT EXISTS color TEXT DEFAULT '';
    ALTER TABLE users ADD COLUMN IF NOT EXISTS proto INT DEFAULT 1;
    CREATE TABLE IF NOT EXISTS receipts (
      id TEXT PRIMARY KEY,
      to_user TEXT NOT NULL,
      created_at TIMESTAMPTZ DEFAULT NOW()
    );
    CREATE TABLE IF NOT EXISTS files (
      id TEXT PRIMARY KEY,
      owner TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      size BIGINT DEFAULT 0,
      created_at TIMESTAMPTZ DEFAULT NOW()
    );
    CREATE TABLE IF NOT EXISTS push_tokens (
      token TEXT PRIMARY KEY,
      user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      topic TEXT NOT NULL,
      team TEXT NOT NULL,
      sandbox BOOLEAN DEFAULT FALSE
    );
    ALTER TABLE receipts ADD COLUMN IF NOT EXISTS failed BOOLEAN DEFAULT FALSE;
    CREATE TABLE IF NOT EXISTS messages (
      id TEXT PRIMARY KEY,
      from_user TEXT NOT NULL,
      to_user TEXT NOT NULL,
      payload TEXT NOT NULL,
      created_at TIMESTAMPTZ DEFAULT NOW(),
      delivered BOOLEAN DEFAULT FALSE
    );
    CREATE INDEX IF NOT EXISTS messages_to_user_idx ON messages (to_user, created_at);
  `);
  console.log("PostgreSQL v3.1 ready");
}

const server = http.createServer(async (req, res) => {
  try {
    let url;
    try {
      url = new URL(req.url, "http://localhost");
      decodeURIComponent(url.pathname);
    } catch {
      return sendJson(res, 400, { error: "Bad request" });
    }

    if (req.method === "GET" && url.pathname === "/health") {
      return sendJson(res, 200, { status: "ok", version: "4.5.0", smtp: !!mailer, online: clients.size });
    }

    // Pulse Store: iOS installs only through a manifest fetched over HTTPS. The app itself is
    // served by the iPhone to itself, so the address inside is always 127.0.0.1.
    if (req.method === "GET" && url.pathname === "/store/install.plist") {
      const q = (name) => url.searchParams.get(name) || "";
      const port = Number(q("port"));
      const title = q("title").replace(/[\u0000-\u001f\ufffe\uffff]/g, "").slice(0, 60) || "App";
      if (!/^\d{4,5}$/.test(q("port")) || port < 1024 || port > 65535 || !/^[0-9a-f-]{36}$/.test(q("token")) ||
          !/^[A-Za-z0-9.-]{3,155}$/.test(q("id")) || !/^[A-Za-z0-9.-]{1,30}$/.test(q("version"))) {
        return sendJson(res, 400, { error: "Bad request" });
      }
      const xml = title.replace(/[&<>]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" })[c]);
      res.writeHead(200, { "Content-Type": "text/xml; charset=utf-8", "Cache-Control": "no-store" });
      return res.end(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>items</key><array><dict>
<key>assets</key><array><dict><key>kind</key><string>software-package</string>
<key>url</key><string>http://127.0.0.1:${port}/${q("token")}/app.ipa</string></dict></array>
<key>metadata</key><dict><key>bundle-identifier</key><string>${q("id")}</string>
<key>bundle-version</key><string>${q("version")}</string><key>kind</key><string>software</string>
<key>title</key><string>${xml}</string></dict></dict></array></dict></plist>`);
    }

    // POST /api/send-code (Yandex / Gmail SMTP 6-digit verification code + 60s rate limit)
    if (req.method === "POST" && url.pathname === "/api/send-code") {
      if (!mailer) return sendJson(res, 503, { error: "SMTP не настроен на сервере" });
      const body = await readJsonBody(req);
      const email = String(body.email || "").trim().toLowerCase();
      if (!email.includes("@")) return sendJson(res, 400, { error: "Некорректный email" });
      const existingEmail = await pool.query("SELECT id FROM users WHERE email = $1", [email]);
      if (existingEmail.rows.length > 0) {
        return sendJson(res, 409, { error: "Этот email уже зарегистрирован. Войдите в аккаунт." });
      }
      const ipKey = `mail:${clientIp(req)}`;
      if (isBlocked(ipKey, 10)) return sendJson(res, 429, { error: "Слишком много запросов. Попробуйте позже." });
      const lastSent = codeRateLimit.get(email) || 0;
      if (Date.now() - lastSent < 60_000) {
        return sendJson(res, 429, { error: "Подождите 60 секунд перед повторной отправкой кода" });
      }
      codeRateLimit.set(email, Date.now());
      addFailure(ipKey, 60 * 60_000);
      const code = String(crypto.randomInt(100000, 1000000));
      emailCodes.set(email, { code, attempts: 0, expiresAt: Date.now() + 10 * 60 * 1000 });
      try {
        await mailer.sendMail({
        from: `"Pulse Messenger" <${process.env.SMTP_USER}>`,
        to: email,
        subject: `Код подтверждения Pulse: ${code}`,
        text: `Ваш код подтверждения для Pulse Messenger: ${code}\nКод действителен 10 минут.`
        });
      } catch (err) {
        console.error("SMTP error:", err.code || "unknown");
        codeRateLimit.delete(email);
        emailCodes.delete(email);
        return sendJson(res, 502, { error: "Не удалось отправить письмо. Попробуйте ещё раз." });
      }
      return sendJson(res, 200, { ok: true });
    }

    // POST /api/register
    if (req.method === "POST" && url.pathname === "/api/register") {
      const body = await readJsonBody(req);
      const email = String(body.email || "").trim().toLowerCase();
      const password = String(body.password || "");
      const code = String(body.code || "").trim();
      const username = String(body.username || "").trim().replace(/^@/, "").toLowerCase();
      const displayName = String(body.display_name || username).trim();
      const publicKey = String(body.public_key || "");

      if (!email.includes("@") || password.length < 6) {
        return sendJson(res, 400, { error: "Введите корректный email и пароль (минимум 6 символов)" });
      }
      if (mailer) {
        const saved = emailCodes.get(email);
        if (saved && saved.code !== code && ++saved.attempts >= 5) emailCodes.delete(email);
        if (!saved || saved.code !== code || saved.expiresAt < Date.now()) {
          return sendJson(res, 400, { error: "Неверный или просроченный 6-значный код с почты" });
        }
      }
      if (!/^[a-z0-9_]{4,24}$/.test(username)) {
        return sendJson(res, 400, { error: "Недопустимый @юзернейм (4–24 символа: a-z, 0-9, _)" });
      }
      const aliasCheck = await pool.query("SELECT owner_username FROM user_aliases WHERE alias = $1", [username]);
      if (aliasCheck.rows.length > 0) {
        return sendJson(res, 409, { error: "Этот @юзернейм уже занят" });
      }

      const id = crypto.randomUUID();
      const hash = hashPassword(password);
      const verified = username === OWNER;
      if (verified && (await pool.query("SELECT 1 FROM users WHERE verified")).rows.length > 0) {
        return sendJson(res, 409, { error: "Этот @юзернейм уже занят" });
      }

      try {
        await pool.query(
          "INSERT INTO users (id, email, username, password_hash, public_key, display_name, verified) VALUES ($1,$2,$3,$4,$5,$6,$7)",
          [id, email, username, hash, publicKey, displayName, verified]
        );
      } catch {
        return sendJson(res, 409, { error: "Email или @юзернейм уже занят" });
      }

      emailCodes.delete(email); // the code is spent only once the account exists
      const token = signToken({ id, username, email });
      return sendJson(res, 200, {
        token,
        user: { id, email, username, display_name: displayName, bio: "", avatar: "⚡️", verified }
      });
    }

    // POST /api/login (only failed attempts count: 5 per 5 minutes)
    if (req.method === "POST" && url.pathname === "/api/login") {
      const body = await readJsonBody(req);
      const email = String(body.email || "").trim().toLowerCase();
      const password = String(body.password || "");
      const ip = clientIp(req);
      const keys = [`login:${ip}:${email}`, `login:${ip}`];
      if (isBlocked(keys[0], 5) || isBlocked(keys[1], 30)) {
        return sendJson(res, 429, { error: "Слишком много попыток входа. Подождите 5 минут." });
      }
      const q = await pool.query("SELECT * FROM users WHERE email = $1", [email]);
      if (q.rows.length === 0 || !verifyPassword(password, q.rows[0].password_hash)) {
        keys.forEach((k) => addFailure(k));
        return sendJson(res, 401, { error: "Неверный email или пароль" });
      }
      const u = q.rows[0];
      if (body.public_key) {
        await pool.query("UPDATE users SET public_key = $1 WHERE id = $2", [String(body.public_key), u.id]);
      }
      const token = signToken({ id: u.id, username: u.username, email: u.email });
      return sendJson(res, 200, {
        token,
        user: { id: u.id, email: u.email, username: u.username, display_name: u.display_name, bio: u.bio, avatar: u.avatar, verified: u.verified }
      });
    }

    // GET /api/users/search?q=... (global search across registered VPS users)
    if (req.method === "GET" && url.pathname === "/api/users/search") {
      const qStr = (url.searchParams.get("q") || "").trim().replace(/^@/, "").toLowerCase();
      if (!qStr) return sendJson(res, 200, []);
      const q = await pool.query(
        `SELECT DISTINCT u.username, u.display_name, u.bio, u.avatar, u.avatar_photo, u.verified, u.last_seen, u.public_key, u.color, u.proto,
          COALESCE((SELECT array_agg(a.alias ORDER BY a.alias) FROM user_aliases a WHERE a.owner_username = u.username), ARRAY[]::TEXT[]) AS extra_usernames
         FROM users u
         LEFT JOIN user_aliases a ON a.owner_username = u.username
         WHERE u.username LIKE $1 OR lower(u.display_name) LIKE $1 OR a.alias LIKE $1
         ORDER BY u.verified DESC, u.username ASC LIMIT 20`,
        [`%${qStr.replace(/[\\%_]/g, "\\$&")}%`]
      );
      const rows = q.rows.map((u) => ({
        ...u,
        is_online: liveSockets(u.username).length > 0,
        last_seen: Number(u.last_seen || 0)
      }));
      return sendJson(res, 200, rows);
    }

    // GET /api/user/:username (supports main username OR any alias in user_aliases + returns extra_usernames & avatar_photo)
    if (req.method === "GET" && url.pathname.startsWith("/api/user/")) {
      const uname = cleanName(decodeURIComponent(url.pathname.slice("/api/user/".length)));
      const aliasRow = await pool.query("SELECT owner_username FROM user_aliases WHERE alias = $1", [uname]);
      const targetUser = aliasRow.rows.length > 0 ? aliasRow.rows[0].owner_username : uname;
      const q = await pool.query(
        `SELECT u.username, u.display_name, u.bio, u.avatar, u.avatar_photo, u.verified, u.public_key, u.last_seen, u.color, u.proto,
          COALESCE((SELECT array_agg(a.alias ORDER BY a.alias) FROM user_aliases a WHERE a.owner_username = u.username), ARRAY[]::TEXT[]) AS extra_usernames
         FROM users u WHERE u.username = $1`,
        [targetUser]
      );
      if (q.rows.length === 0) return sendJson(res, 404, { error: "Not found" });
      const u = q.rows[0];
      return sendJson(res, 200, {
        ...u,
        is_online: liveSockets(u.username).length > 0,
        last_seen: Number(u.last_seen || 0)
      });
    }

    // Authenticated endpoints
    const authHeader = req.headers.authorization || "";
    const session = await loadSession(authHeader.replace(/^Bearer\s+/i, ""));

    if (req.method === "PUT" && url.pathname === "/api/profile") {
      if (!session) return sendJson(res, 401, { error: "Unauthorized" });
      const body = await readJsonBody(req);
      if (typeof body.color === "string" && /^(#[0-9a-f]{6})?$/i.test(body.color)) {
        await pool.query("UPDATE users SET color = $1 WHERE id = $2", [body.color.toLowerCase(), session.id]);
      }
      // A phone whose encryption key changed publishes the new one without signing in again
      if (typeof body.public_key === "string" && /^B[A-Za-z0-9+/]{86}=$/.test(body.public_key)) {
        await pool.query("UPDATE users SET public_key = $1 WHERE id = $2", [body.public_key, session.id]);
      }
      if (body.display_name === undefined && !body.username) return sendJson(res, 200, { ok: true });
      const newUsername = body.username ? String(body.username).trim().replace(/^@/, "").toLowerCase() : null;
      const avatarPhoto = typeof body.avatar_photo === "string" ? body.avatar_photo : null;
      try {
        if (newUsername && /^[a-z0-9_]{4,24}$/.test(newUsername)) {
          const aliasOwner = await pool.query("SELECT owner_username FROM user_aliases WHERE alias = $1", [newUsername]);
          if (aliasOwner.rows.length > 0 && aliasOwner.rows[0].owner_username !== session.username) {
            return sendJson(res, 409, { error: "Этот @юзернейм уже занят" });
          }
          const renamed = newUsername !== session.username;
          if (renamed && newUsername === OWNER) return sendJson(res, 409, { error: "Этот @юзернейм уже занят" });
          await pool.query(
            "UPDATE users SET username = $1, display_name = $2, bio = $3, avatar = $4, avatar_photo = COALESCE($5, avatar_photo) WHERE id = $6",
            [newUsername, String(body.display_name || ""), String(body.bio || ""), String(body.avatar || "⚡️"), avatarPhoto, session.id]
          );
          if (renamed) {
            // Aliases, waiting messages and open connections follow the account, not the old name
            await pool.query("UPDATE user_aliases SET owner_username = $1 WHERE owner_username = $2", [newUsername, session.username]);
            await pool.query("UPDATE messages SET to_user = $1 WHERE to_user = ANY($2)", [userHash(newUsername), [userHash(session.username), session.username]]);
            await pool.query("UPDATE receipts SET to_user = $1 WHERE to_user = $2", [userHash(newUsername), userHash(session.username)]);
            for (const ws of clients.get(session.username) || []) ws.close(4001, "renamed");
          }
          const newToken = signToken({ id: session.id, username: newUsername, email: session.email });
          return sendJson(res, 200, { ok: true, token: newToken, username: newUsername });
        } else {
          await pool.query(
            "UPDATE users SET display_name = $1, bio = $2, avatar = $3, avatar_photo = COALESCE($4, avatar_photo) WHERE id = $5",
            [String(body.display_name || ""), String(body.bio || ""), String(body.avatar || "⚡️"), avatarPhoto, session.id]
          );
          return sendJson(res, 200, { ok: true });
        }
      } catch {
        return sendJson(res, 409, { error: "Этот @юзернейм уже занят" });
      }
    }

    if (req.method === "PUT" && url.pathname === "/api/backup") {
      if (!session) return sendJson(res, 401, { error: "Unauthorized" });
      const body = await readJsonBody(req);
      if (typeof body.encrypted_blob !== "string") return sendJson(res, 400, { error: "Missing blob" });
      await pool.query(
        "INSERT INTO backups (user_id, encrypted_blob, updated_at) VALUES ($1, $2, NOW()) ON CONFLICT (user_id) DO UPDATE SET encrypted_blob = $2, updated_at = NOW()",
        [session.id, body.encrypted_blob]
      );
      return sendJson(res, 200, { ok: true });
    }

    if (req.method === "GET" && url.pathname === "/api/backup") {
      if (!session) return sendJson(res, 401, { error: "Unauthorized" });
      const q = await pool.query("SELECT encrypted_blob, updated_at FROM backups WHERE user_id = $1", [session.id]);
      if (q.rows.length === 0) return sendJson(res, 404, { error: "No backup found" });
      return sendJson(res, 200, q.rows[0]);
    }

    // PUT /api/push registers this iPhone, DELETE forgets it. "supported" = there is a key for the app's team
    if ((req.method === "PUT" || req.method === "DELETE") && url.pathname === "/api/push") {
      if (!session) return sendJson(res, 401, { error: "Unauthorized" });
      const { token, topic, team, sandbox } = await readJsonBody(req);
      if (typeof token !== "string" || !/^[0-9a-f]{64,200}$/.test(token)) return sendJson(res, 400, { error: "Bad token" });
      if (req.method === "DELETE") {
        await pool.query("DELETE FROM push_tokens WHERE token = $1 AND user_id = $2", [token, session.id]);
        return sendJson(res, 200, { ok: true });
      }
      if (!/^[A-Za-z0-9.-]{3,155}$/.test(String(topic)) || !/^[A-Z0-9]{10}$/.test(String(team))) return sendJson(res, 400, { error: "Bad app" });
      await pool.query(
        "INSERT INTO push_tokens (token, user_id, topic, team, sandbox) VALUES ($1, $2, $3, $4, $5) ON CONFLICT (token) DO UPDATE SET user_id = $2, topic = $3, team = $4, sandbox = $5",
        [token, session.id, topic, team, sandbox === true]
      );
      return sendJson(res, 200, { ok: true, supported: apnsKeys.has(team) });
    }

    // PUT and GET /api/files/:id/:piece, DELETE /api/files/:id
    const file = url.pathname.match(/^\/api\/files\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})(?:\/(\d{1,3}))?$/);
    if (file) {
      if (!session) return sendJson(res, 401, { error: "Unauthorized" });
      return await handleFile(req, res, session, file[1], file[2] === undefined ? undefined : Number(file[2]));
    }

    // POST /api/messages/send — stored before the reply; "delivered" arrives later as an ack event
    if (req.method === "POST" && url.pathname === "/api/messages/send") {
      if (!session) return sendJson(res, 401, { error: "Unauthorized" });
      const id = await sendMessage(session.username, await readJsonBody(req));
      return sendJson(res, 200, { ok: true, id, delivered: false });
    }

    // GET /api/messages/pending?ack=1 — new apps confirm with POST /api/messages/ack
    if (req.method === "GET" && url.pathname === "/api/messages/pending") {
      if (!session) return sendJson(res, 401, { error: "Unauthorized" });
      const out = await pendingFor(session.username);
      if (url.searchParams.get("ack") !== "1") {
        const ids = out.map((m) => m.id);
        res.on("finish", () => confirmDelivery(session.username, ids).catch((e) => console.error("Ack error:", e.message)));
      }
      return sendJson(res, 200, out);
    }

    if (req.method === "POST" && url.pathname === "/api/messages/ack") {
      if (!session) return sendJson(res, 401, { error: "Unauthorized" });
      await confirmDelivery(session.username, (await readJsonBody(req)).ids);
      return sendJson(res, 200, { ok: true });
    }

    // DELETE /api/messages/:peer — removes everything still queued between the two users
    if (req.method === "DELETE" && url.pathname.startsWith("/api/messages/")) {
      if (!session) return sendJson(res, 401, { error: "Unauthorized" });
      const me = session.username;
      const peer = cleanName(decodeURIComponent(url.pathname.slice("/api/messages/".length)));
      const mine = [userHash(me), me], theirs = [userHash(peer), peer];
      const q = await pool.query("SELECT id, from_user, to_user FROM messages WHERE to_user = ANY($1)", [[...mine, ...theirs]]);
      const ids = q.rows
        .filter((m) => openSender(m.from_user) === (mine.includes(m.to_user) ? peer : me))
        .map((m) => m.id);
      await pool.query("DELETE FROM messages WHERE id = ANY($1)", [ids]);
      return sendJson(res, 200, { ok: true, deleted: ids.length });
    }

    sendJson(res, 404, { error: "Not found" });
  } catch (err) {
    if (res.headersSent) return res.destroy();
    if (err instanceof HttpError) return sendJson(res, err.status, { error: err.message });
    console.error("API Error:", err.code || "", err.message);
    sendJson(res, 500, { error: "Ошибка сервера" });
  }
});

const wss = new WebSocketServer({ server, path: "/ws", maxPayload: MAX_BODY });
wss.on("error", (e) => console.error("WS server error:", e.message));

function dropSocket(ws) {
  const set = ws.user && clients.get(ws.user);
  if (!set || !set.delete(ws)) return;
  if (set.size === 0) {
    clients.delete(ws.user);
    pool.query("UPDATE users SET last_seen = $1 WHERE username = $2", [Date.now(), ws.user]).catch(() => {});
  }
}

async function handleSocketMessage(ws, msg) {
  if (msg.type === "auth") {
    const session = await loadSession(String(msg.token || ""));
    if (!session) {
      ws.send(JSON.stringify({ type: "auth_error", error: "Invalid or missing JWT token" }));
      return ws.close();
    }
    if (ws.readyState !== 1) return;
    dropSocket(ws);
    ws.user = session.username;
    ws.wantsAck = msg.ack === 1;
    ws.wantsFail = msg.fail === 1;
    // Tells peers which message formats the most recently used app understands
    await pool.query("UPDATE users SET proto = $1 WHERE id = $2", [ws.wantsAck ? 2 : 1, session.id]);
    if (ws.readyState !== 1) return;
    if (!clients.has(ws.user)) clients.set(ws.user, new Set());
    clients.get(ws.user).add(ws);
    ws.send(JSON.stringify({ type: "auth_ok", username: ws.user }));
    pushMessages(ws, await pendingFor(ws.user));
    const done = await pool.query("DELETE FROM receipts WHERE to_user = $1 AND (NOT failed OR $2) RETURNING id, failed", [userHash(ws.user), ws.wantsFail]);
    for (const row of done.rows) ws.send(JSON.stringify({ type: "ack", id: row.id, delivered: !row.failed, failed: row.failed }));
    return;
  }
  if (!ws.user) return;
  if (msg.type === "ack") return confirmDelivery(ws.user, msg.ids);
  if (msg.type === "msg") {
    const id = await sendMessage(ws.user, msg);
    return ws.send(JSON.stringify({ type: "ack", id, delivered: false }));
  }
  if (msg.type === "typing") {
    const target = await resolveUser(cleanName(msg.to));
    for (const peer of target ? liveSockets(target) : []) peer.send(JSON.stringify({ type: "typing", from: ws.user }));
  }
}

wss.on("connection", (ws) => {
  ws.user = null;
  ws.wantsAck = false;
  ws.wantsFail = false;
  ws.isAlive = true;
  ws.pendingPongs = new Map();
  ws.on("error", () => ws.terminate());
  ws.on("close", () => dropSocket(ws));
  ws.on("pong", (data) => {
    ws.isAlive = true;
    const tag = data.toString();
    const ids = ws.pendingPongs.get(tag);
    if (!ids || !ws.user) return;
    ws.pendingPongs.delete(tag);
    confirmDelivery(ws.user, ids).catch((e) => console.error("Ack error:", e.message));
  });
  ws.on("message", async (raw) => {
    try {
      const msg = JSON.parse(raw.toString());
      if (msg && typeof msg === "object") await handleSocketMessage(ws, msg);
    } catch (err) {
      if (err instanceof HttpError) {
        if (ws.readyState === 1) ws.send(JSON.stringify({ type: "error", error: err.message }));
      } else if (!(err instanceof SyntaxError)) {
        console.error("WS error:", err.code || "", err.message);
      }
    }
  });
});

// Drop connections that stopped answering
setInterval(() => {
  for (const ws of wss.clients) {
    if (!ws.isAlive) { ws.terminate(); continue; }
    ws.isAlive = false;
    ws.ping();
  }
}, Number(process.env.HEARTBEAT_MS || 25_000)).unref();

process.on("unhandledRejection", (e) => console.error("Unhandled rejection:", e && e.message));
pool.on("error", (e) => console.error("DB pool error:", e.message));

initDB().then(() => {
  fs.mkdirSync(FILES_DIR, { recursive: true });
  sweep();
  setInterval(sweep, Number(process.env.SWEEP_MS || 3600_000)).unref();
  server.listen(PORT, () => console.log(`Pulse Online Server v4.0 listening on :${PORT}`));
}).catch((e) => {
  console.error("DB init failed:", e.message);
  process.exit(1);
});
