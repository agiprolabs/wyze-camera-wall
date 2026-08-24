// Typed client for camerawall-config.
//
// Secrets are write-only by design: nothing here can read a credential back,
// because the server never sends one. Presence is a boolean.

export type Status = 'online' | 'connecting' | 'offline'
export type Transport = 'tutk' | 'gwell' | 'webrtc-kvs' | 'unknown'

export interface Camera {
  id: string
  name: string
  streamName: string
  status: Status
  transport: Transport
  cloudDependent: boolean
  enabled: boolean
  order: number
  aspect: 'cover' | 'contain'
  audio: boolean
  rtspPath?: string
}

export interface Issue {
  ID: string
  Severity: string
  Scope: string
  Camera: string
  Message: string
  Detail: string
}

export type Presence = Record<string, boolean>

export interface SystemStatus {
  bridgeReachable: boolean
  bridgeStatus?: string
  bridgeVersion?: string
  authFailed: boolean
  authMessage?: string
  issues?: Issue[]
  credentials: Presence
  missingRequired?: string[]
  cameraCount: number
  onlineCount: number
}

export const CREDENTIAL_FIELDS = [
  { key: 'WYZE_EMAIL', label: 'Wyze account email', type: 'email', required: true },
  { key: 'WYZE_PASSWORD', label: 'Wyze password', type: 'password', required: true },
  { key: 'WYZE_API_ID', label: 'API ID', type: 'password', required: true },
  { key: 'WYZE_API_KEY', label: 'API Key', type: 'password', required: true },
  { key: 'WYZE_TOTP_KEY', label: 'TOTP secret', type: 'password', required: false },
] as const

// The setup token is only issued when the service is LAN-bound. Lift it out of
// the URL on first load and keep it in sessionStorage so it stops appearing in
// the address bar, browser history, or a screenshot of the setup screen.
const TOKEN_KEY = 'camerawall.token'

function token(): string | null {
  const url = new URL(window.location.href)
  const fromUrl = url.searchParams.get('token')
  if (fromUrl) {
    sessionStorage.setItem(TOKEN_KEY, fromUrl)
    url.searchParams.delete('token')
    window.history.replaceState({}, '', url.toString())
    return fromUrl
  }
  return sessionStorage.getItem(TOKEN_KEY)
}

export class ApiError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

async function call<T>(path: string, init?: RequestInit): Promise<T> {
  const t = token()
  const res = await fetch(`/api${path}`, {
    ...init,
    headers: {
      'Content-Type': 'application/json',
      ...(t ? { 'X-Setup-Token': t } : {}),
      ...init?.headers,
    },
  })
  if (!res.ok) {
    let msg = `HTTP ${res.status}`
    try {
      const body = await res.json()
      if (body?.error) msg = body.error
    } catch { /* non-JSON error body */ }
    throw new ApiError(msg, res.status)
  }
  return res.json() as Promise<T>
}

export const api = {
  status: () => call<SystemStatus>('/status'),

  cameras: () => call<{ cameras: Camera[]; bridgeReachable: boolean }>('/cameras'),

  // Only the fields present are changed; omitted keys are left untouched.
  saveCredentials: (values: Record<string, string>) =>
    call<{ stored: string[]; credentials: Presence; missingRequired?: string[]; note?: string }>(
      '/credentials',
      { method: 'POST', body: JSON.stringify(values) },
    ),

  clearCredentials: () =>
    call<{ credentials: Presence }>('/credentials', { method: 'DELETE' }),

  updateCamera: (id: string, patch: Partial<Pick<Camera, 'name' | 'enabled' | 'order' | 'aspect' | 'audio'>>) =>
    call<{ status: string }>(`/cameras/${encodeURIComponent(id)}`, {
      method: 'PUT',
      body: JSON.stringify(patch),
    }),
}
