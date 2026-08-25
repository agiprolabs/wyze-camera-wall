import { useCallback, useEffect, useState } from 'react'
import { api, ApiError, type DiscoveredCamera, type Display, type Stage, type Status } from './api'

const STEPS: { id: Stage; label: string }[] = [
  { id: 'credentials', label: 'Wyze account' },
  { id: 'cameras', label: 'Cameras' },
  { id: 'display', label: 'Display' },
  { id: 'ready', label: 'Done' },
]

export default function App() {
  const [status, setStatus] = useState<Status | null>(null)
  const [viewing, setViewing] = useState<Stage | null>(null)
  const [error, setError] = useState<string | null>(null)

  const refresh = useCallback(async () => {
    try {
      setStatus(await api.status())
      setError(null)
    } catch (e) {
      setError(e instanceof ApiError && e.status === 401
        ? 'Setup token required — open the link printed in the service log.'
        : 'Camera service unavailable.')
    }
  }, [])

  useEffect(() => {
    void refresh()
    const t = setInterval(() => void refresh(), 5000)
    return () => clearInterval(t)
  }, [refresh])

  // The wizard follows the service's stage, but once setup is complete the
  // operator can step back to any screen to change something.
  const stage = viewing ?? status?.stage ?? 'credentials'
  const reached = STEPS.findIndex(s => s.id === (status?.stage ?? 'credentials'))

  return (
    <div className="app">
      <header>
        <h1>Camera Wall</h1>
        <p className="sub">Setup</p>
      </header>

      <ol className="steps">
        {STEPS.map((s, i) => (
          <li
            key={s.id}
            className={[
              s.id === stage ? 'current' : '',
              i < reached ? 'done' : '',
              i <= reached ? 'clickable' : '',
            ].join(' ')}
            onClick={() => i <= reached && setViewing(s.id)}
          >
            <span className="num">{i < reached ? '✓' : i + 1}</span>
            {s.label}
          </li>
        ))}
      </ol>

      {error && <div className="banner error">{error}</div>}
      {status && !status.go2rtcReady && (
        <div className="banner warn">Starting the streaming engine…</div>
      )}

      {stage === 'credentials' && <CredentialsStep onDone={() => { setViewing(null); void refresh() }} status={status} />}
      {stage === 'cameras' && <CamerasStep onDone={() => { setViewing(null); void refresh() }} />}
      {stage === 'display' && <DisplayStep onDone={() => { setViewing(null); void refresh() }} />}
      {stage === 'ready' && <ReadyStep status={status} onEdit={setViewing} />}

      <footer>Local network only. Never expose this to the internet — use a VPN for remote access.</footer>
    </div>
  )
}

/* ------------------------------------------------------------------ step 1 */

function CredentialsStep({ onDone, status }: { onDone: () => void; status: Status | null }) {
  const [v, setV] = useState({ email: '', password: '', apiId: '', apiKey: '' })
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState<{ message: string; remedy?: string } | null>(null)

  async function submit(e: React.FormEvent) {
    e.preventDefault()
    setBusy(true); setErr(null)
    try {
      await api.signIn(v)
      onDone()
    } catch (e) {
      if (e instanceof ApiError) setErr({ message: e.message, remedy: e.remedy })
      else setErr({ message: 'Sign-in failed.' })
    } finally { setBusy(false) }
  }

  return (
    <section className="card">
      <h2>Connect your Wyze account</h2>
      {status?.email && <p className="hint">Currently signed in as <strong>{status.email}</strong>.</p>}

      <details className="explain" open>
        <summary>You'll need an API Key — here's how to get one</summary>
        <ol>
          <li>
            Open the <a href="https://developer-api-console.wyze.com/#/apikey/view" target="_blank" rel="noreferrer">
            Wyze Developer Console</a> and sign in.
          </li>
          <li>Create an API Key. You'll get two values: an <strong>API ID</strong> and an <strong>API Key</strong>.</li>
          <li>Copy them now — <strong>the Key is shown only once.</strong></li>
        </ol>
        <p className="note">
          The API Key identifies the app, not you, so your email and password are still
          needed. They're stored in the macOS Keychain and never written to disk in plain text.
        </p>
      </details>

      <details className="explain">
        <summary>Two-factor authentication must be off</summary>
        <p>
          The streaming engine can't answer a 2FA challenge — there's no place for it to
          enter a code. If your account has 2FA enabled, turn it off in the Wyze app under
          <strong> Account → Two-Factor Authentication</strong>.
        </p>
        <p className="note">
          Consider using a dedicated Wyze account for this appliance, with your cameras
          shared to it, and keep 2FA on your personal account.
        </p>
      </details>

      <details className="explain">
        <summary>Signing in with Google or Apple?</summary>
        <p>
          That won't work here — those sign-ins don't produce anything an API client can use.
          Use <strong>Forgot password</strong> at wyze.com/login with the <em>same email address</em>
          {' '}to add a password to your existing account. Both sign-in methods will work afterwards.
        </p>
      </details>

      <form onSubmit={submit}>
        <Field label="Wyze email" type="email" value={v.email} onChange={x => setV({ ...v, email: x })} />
        <Field label="Wyze password" type="password" value={v.password} onChange={x => setV({ ...v, password: x })} />
        <Field label="API ID" type="password" value={v.apiId} onChange={x => setV({ ...v, apiId: x })} />
        <Field label="API Key" type="password" value={v.apiKey} onChange={x => setV({ ...v, apiKey: x })} />

        {err && (
          <div className="banner error">
            <strong>{err.message}</strong>
            {err.remedy && <p>{err.remedy}</p>}
          </div>
        )}

        <div className="actions">
          <button type="submit" disabled={busy || !status?.go2rtcReady}>
            {busy ? 'Signing in…' : 'Sign in & find cameras'}
          </button>
        </div>
      </form>
    </section>
  )
}

function Field({ label, type, value, onChange }: {
  label: string; type: string; value: string; onChange: (v: string) => void
}) {
  return (
    <label className="field">
      <span className="label-row"><span>{label}</span></span>
      <input type={type} autoComplete="off" spellCheck={false}
        value={value} onChange={e => onChange(e.target.value)} />
    </label>
  )
}

/* ------------------------------------------------------------------ step 2 */

function CamerasStep({ onDone }: { onDone: () => void }) {
  const [cams, setCams] = useState<DiscoveredCamera[] | null>(null)
  const [sel, setSel] = useState<Record<string, boolean>>({})
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState<string | null>(null)

  useEffect(() => {
    void (async () => {
      try {
        const r = await api.cameras()
        setCams(r.cameras)
        setSel(Object.fromEntries(r.cameras.map(c => [c.mac, c.selected])))
        if (r.error) setErr(r.error)
      } catch (e) { setErr(e instanceof Error ? e.message : 'Discovery failed') }
    })()
  }, [])

  const remote = cams?.filter(c => c.site === 'remote') ?? []

  async function save() {
    setBusy(true)
    try { await api.selectCameras(sel); onDone() }
    catch (e) { setErr(e instanceof Error ? e.message : 'Save failed') }
    finally { setBusy(false) }
  }

  if (!cams) return <section className="card"><h2>Cameras</h2><p className="hint">Finding your cameras…</p></section>

  return (
    <section className="card">
      <h2>Choose cameras for this screen</h2>
      <p className="hint">
        Cameras on this network are selected by default. You can change any of them.
      </p>
      {err && <div className="banner error">{err}</div>}

      <ul className="cameras">
        {cams.map(c => (
          <li key={c.mac} className={`camera ${sel[c.mac] ? '' : 'disabled'}`}>
            <input type="checkbox" checked={!!sel[c.mac]}
              onChange={e => setSel({ ...sel, [c.mac]: e.target.checked })} />
            <span className="name-static">{c.name}</span>
            <span className={`badge ${c.site === 'local' ? 'local' : 'cloud'}`}
              title={c.site === 'local'
                ? 'On this network — streams directly and keeps working during an internet outage.'
                : 'At another location — this Mac cannot reach it.'}>
              {c.site === 'local' ? 'This location' : 'Another location'}
            </span>
            <span className="meta">{c.model} · {c.ip}</span>
          </li>
        ))}
      </ul>

      {remote.length > 0 && (
        <p className="note">
          {remote.length} camera{remote.length > 1 ? 's are' : ' is'} at a different location and
          can't be reached from here. Install Camera Wall on a Mac at that site — the same
          account and the same app will pick {remote.length > 1 ? 'them' : 'it'} up automatically.
        </p>
      )}

      <div className="actions">
        <button onClick={save} disabled={busy || !Object.values(sel).some(Boolean)}>
          {busy ? 'Saving…' : 'Continue'}
        </button>
      </div>
    </section>
  )
}

/* ------------------------------------------------------------------ step 3 */

function DisplayStep({ onDone }: { onDone: () => void }) {
  const [displays, setDisplays] = useState<Display[] | null>(null)
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState<string | null>(null)

  useEffect(() => {
    void (async () => {
      try {
        const r = await api.displays()
        setDisplays(r.displays)
        if (r.error) setErr(r.error)
      } catch (e) { setErr(e instanceof Error ? e.message : 'Could not list displays') }
    })()
  }, [])

  async function choose(id: number) {
    setBusy(true)
    try { await api.selectDisplay(id); onDone() }
    catch (e) { setErr(e instanceof Error ? e.message : 'Save failed') }
    finally { setBusy(false) }
  }

  if (!displays) return <section className="card"><h2>Display</h2><p className="hint">Looking for screens…</p></section>

  return (
    <section className="card">
      <h2>Which screen should the wall use?</h2>
      <p className="hint">Usually the TV connected over HDMI.</p>
      {err && <div className="banner error">{err}</div>}

      <ul className="displays">
        {displays.map(d => (
          <li key={d.id}>
            <button className={`display ${d.selected ? 'chosen' : ''}`}
              disabled={busy} onClick={() => choose(d.id)}>
              <span className="display-name">
                {d.name}
                {d.isBuiltin && <em> · built-in</em>}
              </span>
              <span className="meta">
                {d.width}×{d.height}{d.refreshHz > 0 && ` @ ${d.refreshHz}Hz`}
              </span>
            </button>
          </li>
        ))}
      </ul>

      {displays.length === 1 && (
        <p className="note">
          Only one screen is connected. If the TV isn't plugged in yet, connect it over HDMI
          and reload this page.
        </p>
      )}
    </section>
  )
}

/* ------------------------------------------------------------------ step 4 */

function ReadyStep({ status, onEdit }: { status: Status | null; onEdit: (s: Stage) => void }) {
  return (
    <section className="card">
      <h2>Ready</h2>
      <p className="hint">
        {status?.camerasEnabled} camera{status?.camerasEnabled === 1 ? '' : 's'} configured.
        The wall starts automatically when this Mac boots.
      </p>

      <dl className="summary">
        <dt>Account</dt><dd>{status?.email}</dd>
        <dt>Cameras</dt><dd>{status?.camerasEnabled} selected</dd>
        <dt>Streaming</dt><dd>{status?.go2rtcReady ? 'Running' : 'Starting…'}</dd>
      </dl>

      <div className="actions">
        <button onClick={() => onEdit('cameras')}>Change cameras</button>
        <button onClick={() => onEdit('display')}>Change screen</button>
      </div>

      <p className="note">
        To move the wall to another location, install this app on a Mac there and sign in with
        the same account. It will find that site's cameras on its own.
      </p>
    </section>
  )
}
