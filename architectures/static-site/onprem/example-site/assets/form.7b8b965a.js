// Contact form: fetch a challenge, solve the proof of work, post JSON. The payload is the ALTCHA format,
// so the official widget (https://altcha.org) can replace this file without changing the server.
const form = document.getElementById('contact');
const status = document.getElementById('status');

async function sha256hex(text) {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

async function solve() {
  const c = await (await fetch('/api/challenge')).json();
  for (let n = 0; n <= c.maxnumber; n++) {
    if ((await sha256hex(c.salt + n)) === c.challenge) {
      return btoa(JSON.stringify({ algorithm: c.algorithm, challenge: c.challenge, number: n, salt: c.salt, signature: c.signature }));
    }
  }
  throw new Error('challenge not solved');
}

form.addEventListener('submit', async (event) => {
  event.preventDefault();
  status.textContent = 'Sending…';
  const data = Object.fromEntries(new FormData(form));
  data.altcha = await solve();
  const body = JSON.stringify(data);
  // CloudFront OAC in front of a Lambda function URL needs the body hash; other platforms ignore it.
  const res = await fetch('/api/contact', {
    method: 'POST',
    body,
    headers: { 'content-type': 'application/json', 'x-amz-content-sha256': await sha256hex(body) },
  });
  status.textContent = res.ok ? 'Thank you, we will get back to you.' : 'Error: ' + (await res.json()).error;
});
