import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

// Build straight into the Go binary's embed directory so `go build` always
// ships the current dashboard. Relative base keeps it origin-agnostic.
export default defineConfig({
  plugins: [react()],
  base: './',
  build: { outDir: '../cmd/camerawall-config/dist', emptyOutDir: true },
  server: { proxy: { '/api': 'http://127.0.0.1:5081' } },
})
