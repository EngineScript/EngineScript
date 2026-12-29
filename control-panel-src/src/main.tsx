import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { App } from "./app";
import "./index.css";

const root = document.getElementById("root");
// The installer writes the version into the page (admin-control-panel-install.sh)
const version = document.querySelector<HTMLMetaElement>("meta[name=\"dashboard-version\"]")?.content ?? "";

if (root) {
  createRoot(root).render(
    <StrictMode>
      <App version={`v${version}`} />
    </StrictMode>
  );
}
