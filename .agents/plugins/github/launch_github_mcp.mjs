import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";

function resolveGhToken() {
  if (process.env.GITHUB_PERSONAL_ACCESS_TOKEN) {
    return process.env.GITHUB_PERSONAL_ACCESS_TOKEN.trim();
  }
  const candidates = [
    "gh",
    path.join(process.env.LOCALAPPDATA || "", "Programs", "gh", "bin", "gh.exe"),
  ];
  for (const bin of candidates) {
    if (bin !== "gh" && !fs.existsSync(bin)) continue;
    try {
      const tok = execFileSync(bin, ["auth", "token"], {
        encoding: "utf8",
        stdio: ["ignore", "pipe", "ignore"],
      }).trim();
      if (tok) return tok;
    } catch {
      // Try next candidate
    }
  }
  return "";
}

const token = resolveGhToken();
const env = { ...process.env };
if (token) {
  env.GITHUB_PERSONAL_ACCESS_TOKEN = token;
}

const isWin = process.platform === "win32";
const child = spawn(
  isWin ? "npx.cmd" : "npx",
  ["-y", "@modelcontextprotocol/server-github"],
  {
    stdio: "inherit",
    env,
    shell: isWin,
  }
);

child.on("exit", (code) => process.exit(code ?? 0));
