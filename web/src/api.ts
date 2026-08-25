// Client for the camerawall control plane.
//
// Credentials are write-only: they go up during sign-in and never come back.

export type Stage = 'credentials' | 'cameras' | 'display' | 'ready'

export interface Status {
  stage: Stage
  go2rtcRunning: boolean
  go2rtcReady: boolean
  email: string
  credentialsSet: boolean
  camerasEnabled: number
  displayId: number
}

export interface DiscoveredCamera {
  mac: string
  name: string
  streamName: string
  model: string
  ip: string
  site: 'local' | 'remote' | 'unknown'
  selected: boolean
  order: number
}

export interface Display {
  id: number
  name: string
  width: number
  height: number
  refreshHz: number
  isBuiltin: boolean
  isMain: boolean
  selected: boolean
}

export class ApiError extends Error {
  constructor(
    message: string,
    readonly status: number,
    /** Set when Wyze demanded a second factor — see `remedy`. */
    readonly needsMfa = false,
    readonly remedy?: string,
  ) {
    super(message)
  }
}

// The setup token only exists when the service is LAN-bound. Lift it out of
// the URL on first load so it stops appearing in the address bar, history, or
// a screenshot of the setup screen.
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
  const text = await res.text()
  let body: any = {}
  try { body = text ? JSON.parse(text) : {} } catch { /* non-JSON */ }

  if (!res.ok) {
    throw new ApiError(body?.error ?? `HTTP ${res.status}`, res.status, !!body?.needsMfa, body?.remedy)
  }
  return body as T
}

export const api = {
  status: () => call<Status>('/status'),

  signIn: (v: { email: string; password: string; apiId: string; apiKey: string }) =>
    call<{ cameras: number }>('/signin', { method: 'POST', body: JSON.stringify(v) }),

  cameras: () => call<{ cameras: DiscoveredCamera[]; error?: string }>('/cameras'),

  selectCameras: (selected: Record<string, boolean>) =>
    call<{ status: string }>('/cameras', { method: 'POST', body: JSON.stringify({ selected }) }),

  displays: () => call<{ displays: Display[]; error?: string }>('/displays'),

  selectDisplay: (id: number) =>
    call<{ status: string }>('/displays', { method: 'POST', body: JSON.stringify({ id }) }),
}
