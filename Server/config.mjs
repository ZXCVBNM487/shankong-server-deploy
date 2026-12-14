import { readFileSync } from 'node:fs';

function integer(env, key, fallback, min, max) {
  const value = env[key] ?? String(fallback);
  if (!/^\d+$/.test(value) || Number(value) < min || Number(value) > max) {
    throw new Error(`${key} 必须在 ${min} 到 ${max} 之间。`);
  }
  return Number(value);
}

function flag(env, key) {
  const value = env[key] ?? '0';
  if (value !== '0' && value !== '1') {
    throw new Error(`${key} 必须为 0 或 1。`);
  }
  return value === '1';
}

function urls(env, key, protocol) {
  const values = (env[key] ?? '').split(',').map(value => value.trim()).filter(Boolean);
  if (values.length > 6 || values.some(value => !protocol.test(value))) {
    throw new Error(`${key} 包含无效的 ICE 服务地址。`);
  }
  return values;
}

const address = String.raw`(?:[A-Za-z0-9.-]+|\[[A-Fa-f0-9:]+\])(?::\d{1,5})?`;
const stunAddress = new RegExp(`^stuns?:${address}$`);
const turnAddress = new RegExp(`^turns?:${address}(?:\\?transport=(?:udp|tcp))?$`);
const RELAY_POLICIES = ['off', 'auto', 'force'];

export function readConfig(env = process.env) {
  const stunUrls = urls(env, 'STUN_URLS', stunAddress);
  const turnUrls = urls(env, 'TURN_URLS', turnAddress);
  const relayPolicy = env.RELAY_POLICY ?? 'off';
  if (!RELAY_POLICIES.includes(relayPolicy)) {
    throw new Error('RELAY_POLICY 必须为 off、auto 或 force。');
  }
  const turnSecret = env.TURN_SECRET_FILE
    ? readFileSync(env.TURN_SECRET_FILE, 'utf8').trim()
    : env.TURN_SECRET ?? '';
  if (turnSecret && turnSecret.length < 16) {
    throw new Error('TURN_SECRET 至少需要 16 个字符。');
  }
  // With the default off policy, leftover TURN settings are ignored entirely:
  // an operator must opt in explicitly before any traffic can be relayed.
  if (relayPolicy !== 'off' && (!turnUrls.length || !turnSecret)) {
    throw new Error(`RELAY_POLICY=${relayPolicy} 时需要同时配置 TURN_URLS 和 TURN_SECRET。`);
  }
  // Advertising turns: while coturn runs without TLS can never connect. Catch
  // the contradiction at startup instead of letting clients fail to connect.
  const requireTlsValue = env.TURN_REQUIRE_TLS ?? '1';
  if (requireTlsValue !== '0' && requireTlsValue !== '1') {
    throw new Error('TURN_REQUIRE_TLS 必须为 0 或 1。');
  }
  const requireTls = requireTlsValue === '1';
  if (relayPolicy !== 'off' && !requireTls && turnUrls.some(url => /^turns:/i.test(url))) {
    throw new Error('TURN_URLS 使用 turns: 时不能把 TURN_REQUIRE_TLS 设为 0。');
  }
  const smtpUser = env.SMTP_USER ?? '';
  const smtpPassword = env.SMTP_PASSWORD_FILE
    ? readFileSync(env.SMTP_PASSWORD_FILE, 'utf8').trim()
    : env.SMTP_PASSWORD ?? '';
  if (Boolean(smtpUser) !== Boolean(smtpPassword)) {
    throw new Error('请同时配置 SMTP_USER 和 SMTP_PASSWORD_FILE。');
  }

  const host = env.HOST ?? '127.0.0.1';
  const trustLoopbackProxy = flag(env, 'TRUST_LOOPBACK_PROXY');
  const requireProxyTls = flag(env, 'REQUIRE_PROXY_TLS');
  if (trustLoopbackProxy && host !== '127.0.0.1' && host !== '::1') {
    throw new Error('信任代理时 HOST 必须是回环地址。');
  }
  if (requireProxyTls && !trustLoopbackProxy) {
    throw new Error('启用 REQUIRE_PROXY_TLS 时请同时启用 TRUST_LOOPBACK_PROXY。');
  }

  return {
    host,
    port: integer(env, 'PORT', 8787, 1, 65535),
    maxConnections: integer(env, 'MAX_CONNECTIONS', 512, 4, 8192),
    maxConnectionsPerIp: integer(env, 'MAX_CONNECTIONS_PER_IP', 32, 2, 8192),
    attemptsPerIp: integer(env, 'ATTEMPTS_PER_IP', 48, 4, 10000),
    invitationMs: integer(env, 'INVITATION_SECONDS', 600, 30, 1800) * 1000,
    sessionMs: integer(env, 'SESSION_SECONDS', 7200, 60, 86400) * 1000,
    waitForActionMs: 12000,
    heartbeatMs: 15000,
    trustLoopbackProxy,
    requireProxyTls,
    stunUrls,
    turnUrls,
    turnSecret,
    relayPolicy,
    accountDb: env.ACCOUNT_DB ?? 'accounts.sqlite',
    smtp: smtpUser ? {
      user: smtpUser,
      password: smtpPassword,
      host: env.SMTP_HOST ?? 'smtp.qq.com',
      port: integer(env, 'SMTP_PORT', 465, 1, 65535)
    } : null
  };
}
