import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

// Im Container baut Vite nach dist/, Flask liefert es aus.
// Im Dev-Modus (/api, /feed.xml) auf den lokalen Flask-Server pro­xyen.
export default defineConfig({
  plugins: [react()],
  build: { outDir: "dist", emptyOutDir: true },
  server: {
    proxy: {
      "/api": "http://127.0.0.1:8770",
      "/feed.xml": "http://127.0.0.1:8770",
    },
  },
});