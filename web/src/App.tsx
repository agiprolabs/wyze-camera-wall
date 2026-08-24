import { useCallback, useEffect, useState } from 'react'
import {
  api, ApiError, CREDENTIAL_FIELDS,
  type Camera, type SystemStatus, type Transport,
} from './api'

/** Poll interval. Slow enough to be invisible, fast enough that entering
 *  credentials feels like it did something. */
const POLL_MS = 4000

export default function App() {
  const [status, setStatus] = useState<SystemStatus | null>(null)
  const [cameras, setCameras] = useState<Camera[]>([])
  const [error, setError] = useState<string | null>(null)

  const refresh = useCallback(async () => {
    try {
      const [s, c] = await Promise.all([api.status(), api.cameras()])
      setStatus(s)
      setCameras(c.cameras)
      setError(null)
    } catch (e) {
      setError(e instanceof ApiError && e.status === 401
        ? 'Setup token required. Open the link printed in the service log.'
        : e instanceof Error ? e.message : 'Unreachable')
    }
  }, [])

  useEffect(() => {
    void refresh()
    const t = setInterval(() => void refresh(), POLL_MS)
    return () => clearInterval(t)
  }, [refresh])

  return (
    <div className="app">
      <header>
        <h1>Camera Wall</h1>
        <p className="sub">Local setup &amp; administration</p>
      </header>

      {error && <div className="banner error">{error}</div>}
      {status && <StatusPanel status={status} />}

      <Credentials status={status} onSaved={refresh} />
      <Cameras cameras={cameras} bridgeReachable={status?.bridgeReachable ?? false} onChanged={refresh} />

      <footer>
        Local network only. Never expose this to the internet — use a VPN for remote access.
      </footer>
    </div>
  )
}

function StatusPanel({ status }: { status: SystemStatus }) {
  // Three distinct failure states that people habitually conflate. Each has a
  // different fix, so each gets its own message.
  const state = !status.bridgeReachable
    ? { tone: 'warn', title: 'Bridge not running',
        detail: 'Start it with scripts/run-bridge.sh. Credentials can still be entered below.' }
    : status.authFailed
    ? { tone: 'error', title: 'Wyze sign-in failed',
        detail: status.authMessage ?? 'Check the credentials below.' }
    : status.cameraCount === 0
    ? { tone: 'warn', title: 'Signed in, no cameras found',
        detail: 'The account authenticated but reported no cameras.' }
    : { tone: 'ok', title: `${status.onlineCount} of ${status.cameraCount} cameras online`,
        detail: 'Bridge healthy.' }

  return (
    <section className={`status ${state.tone}`}>
      <div className="status-main">
        <span className={`dot ${state.tone}`} aria-hidden />
        <div>
          <strong>{state.title}</strong>
          <p>{state.detail}</p>
        </div>
      </div>
      {status.bridgeVersion && <span className="version">bridge {status.bridgeVersion}</span>}
    </section>
  )
}

function Credentials({ status, onSaved }: { status: SystemStatus | null; onSaved: () => void }) {
  const [values, setValues] = useState<Record<string, string>>({})
  const [saving, setSaving] = useState(false)
  const [note, setNote] = useState<string | null>(null)
  const presence = status?.credentials ?? {}

  async function save(e: React.FormEvent) {
    e.preventDefault()
    // Only send fields actually typed into — a blank box means "leave alone",
    // not "erase", so a partial edit can't wipe a stored secret.
    const dirty = Object.fromEntries(Object.entries(values).filter(([, v]) => v !== ''))
    if (Object.keys(dirty).length === 0) return
    setSaving(true)
    try {
      const res = await api.saveCredentials(dirty)
      setValues({})
      setNote(res.note ?? 'Saved.')
      onSaved()
    } catch (e) {
      setNote(e instanceof Error ? e.message : 'Save failed')
    } finally {
      setSaving(false)
    }
  }

  return (
    <section className="card">
      <h2>Wyze credentials</h2>
      <p className="hint">
        All four are required. The API ID and Key come from the{' '}
        <a href="https://developer-api-console.wyze.com/#/apikey/view" target="_blank" rel="noreferrer">
          Wyze Developer Console
        </a>. Stored in the macOS Keychain — never written to disk, and never shown again.
      </p>

      <form onSubmit={save}>
        {CREDENTIAL_FIELDS.map((f) => (
          <label key={f.key} className="field">
            <span className="label-row">
              <span>{f.label}{f.required && <em className="req"> required</em>}</span>
              <span className={`chip ${presence[f.key] ? 'set' : 'unset'}`}>
                {presence[f.key] ? 'set' : 'not set'}
              </span>
            </span>
            <input
              type={f.type}
              autoComplete="off"
              spellCheck={false}
              placeholder={presence[f.key] ? 'unchanged — type to replace' : 'not set'}
              value={values[f.key] ?? ''}
              onChange={(e) => setValues((v) => ({ ...v, [f.key]: e.target.value }))}
            />
            {f.key === 'WYZE_TOTP_KEY' && (
              <small className="hint">
                The long base32 secret revealed when pairing an <strong>authenticator app</strong>,
                not a 6-digit code. It is what lets the wall sign in unattended after a reboot.
                SMS and email 2FA cannot be automated — they will pass setup and then fail
                every power cut. Signing in with Google? See <code>docs/CREDENTIALS.md</code>.
              </small>
            )}
          </label>
        ))}

        <div className="actions">
          <button type="submit" disabled={saving}>{saving ? 'Saving…' : 'Save credentials'}</button>
          <button type="button" className="danger" disabled={saving}
            onClick={async () => { await api.clearCredentials(); setValues({}); onSaved() }}>
            Clear all
          </button>
        </div>
        {note && <p className="note">{note}</p>}
      </form>
    </section>
  )
}

const TRANSPORT_LABEL: Record<Transport, string> = {
  'tutk': 'TUTK · local',
  'gwell': 'Gwell · local',
  'webrtc-kvs': 'Cloud signalling',
  'unknown': 'Unknown',
}

function Cameras({ cameras, bridgeReachable, onChanged }: {
  cameras: Camera[]; bridgeReachable: boolean; onChanged: () => void
}) {
  if (!bridgeReachable) {
    return (
      <section className="card">
        <h2>Cameras</h2>
        <p className="hint">Cameras appear once the bridge is running and signed in.</p>
      </section>
    )
  }
  return (
    <section className="card">
      <h2>Cameras <span className="count">{cameras.length}</span></h2>
      {cameras.length === 0 && <p className="hint">No cameras discovered yet.</p>}
      <ul className="cameras">
        {cameras.map((c) => <CameraRow key={c.id} cam={c} onChanged={onChanged} />)}
      </ul>
    </section>
  )
}

function CameraRow({ cam, onChanged }: { cam: Camera; onChanged: () => void }) {
  const [name, setName] = useState(cam.name)
  useEffect(() => setName(cam.name), [cam.name])

  const patch = async (p: Parameters<typeof api.updateCamera>[1]) => {
    await api.updateCamera(cam.id, p)
    onChanged()
  }

  return (
    <li className={`camera ${cam.enabled ? '' : 'disabled'}`}>
      <span className={`dot ${cam.status}`} title={cam.status} aria-hidden />
      <input
        className="name"
        value={name}
        onChange={(e) => setName(e.target.value)}
        onBlur={() => name !== cam.name && patch({ name })}
        aria-label={`Name for ${cam.streamName}`}
      />
      <span className={`badge ${cam.cloudDependent ? 'cloud' : 'local'}`}
        title={cam.cloudDependent
          ? 'Needs the internet for every session. Going offline during an outage is expected, not a fault.'
          : 'Streams direct over the LAN. Survives an internet outage.'}>
        {TRANSPORT_LABEL[cam.transport]}
      </span>
      <label className="toggle">
        <input type="checkbox" checked={cam.enabled}
          onChange={(e) => patch({ enabled: e.target.checked })} />
        <span>Show</span>
      </label>
    </li>
  )
}
