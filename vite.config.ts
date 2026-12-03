import { defineConfig, loadEnv } from "vite";
import react from "@vitejs/plugin-react";
import tailwindcss from "@tailwindcss/vite";

// `envDir: false`: only environment variables are read, never `.env` files.
// The mode only selects `.env` files, so its value has no effect here.
const host = loadEnv("development", false, "TAURI_").TAURI_DEV_HOST;

// https://vite.dev/config/
export default defineConfig(() => ({
  plugins: [react(), tailwindcss()],

  // Two HTML entries: the main window and the experimental `glass-lab`
  // window (PoC 2.1.2). Each one gets its own JS/CSS bundle.
  build: {
    rolldownOptions: {
      input: {
        main: "index.html",
        glassLab: "glass-lab.html",
      },
    },
  },

  // Vite options tailored for Tauri development and only applied in `tauri dev` or `tauri build`
  //
  // 1. prevent Vite from obscuring rust errors
  clearScreen: false,
  // 2. tauri expects a fixed port, fail if that port is not available
  server: {
    port: 1420,
    strictPort: true,
    host: host || false,
    hmr: host
      ? {
          protocol: "ws",
          host,
          port: 1421,
        }
      : undefined,
    watch: {
      // 3. tell Vite to ignore watching `src-tauri`
      ignored: ["**/src-tauri/**"],
    },
  },
}));
