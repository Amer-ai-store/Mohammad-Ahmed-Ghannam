import { X509Certificate } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [input, output, openssl = 'openssl'] = process.argv.slice(2);
const pem = process.env.ERP_RELEASE_RECIPIENT_CERT_PEM;
const expected = process.env.ERP_RELEASE_RECIPIENT_SHA256?.replaceAll(':', '').toLowerCase();
if (!input || !output || !pem || !/^[a-f0-9]{64}$/.test(expected ?? '')) {
  throw new Error('RELEASE_ENCRYPTION_CONFIGURATION_REQUIRED');
}
const cert = new X509Certificate(pem);
const thumbprint = cert.fingerprint256.replaceAll(':', '').toLowerCase();
if (thumbprint !== expected || cert.publicKey.asymmetricKeyType !== 'rsa' ||
    cert.publicKey.asymmetricKeyDetails.modulusLength < 2048 ||
    Date.parse(cert.validFrom) > Date.now() || Date.parse(cert.validTo) < Date.now()) {
  throw new Error('RELEASE_RECIPIENT_CERTIFICATE_REJECTED');
}

const scratch = mkdtempSync(join(tmpdir(), 'jawafa-release-'));
try {
  const recipient = join(scratch, 'recipient.pem');
  writeFileSync(recipient, cert.toString(), { mode: 0o600 });
  const result = spawnSync(openssl, [
    'cms', '-encrypt', '-binary', '-aes-256-gcm', '-outform', 'DER',
    '-in', input, '-out', output, recipient,
  ], { stdio: 'ignore' });
  if (result.status !== 0) {
    rmSync(output, { force: true });
    throw new Error('RELEASE_ENCRYPTION_FAILED');
  }
} finally {
  rmSync(scratch, { recursive: true, force: true });
}
