import { invoke } from "@tauri-apps/api/core";
import { useState } from "react";

const messages = {
  idle: "Aguardando o primeiro teste.",
  pending: "Aguardando a resposta do Rust…",
  success: "Comunicação confirmada. O Rust respondeu ao teste.",
  error: "Não foi possível confirmar a comunicação. Tente novamente.",
};

export default function App() {
  const [status, setStatus] = useState<keyof typeof messages>("idle");

  async function testConnection() {
    if (status === "pending") return;

    setStatus("pending");
    try {
      const reply = await invoke<string>("greet", { name: "React" });
      setStatus(reply.trim() ? "success" : "error");
    } catch {
      setStatus("error");
    }
  }

  return (
    <main className="mx-auto flex min-h-dvh max-w-2xl flex-col justify-center gap-8 px-6 py-10">
      <header>
        <p className="mb-3 text-sm font-medium text-secondary">Em desenvolvimento</p>
        <h1 className="text-4xl font-semibold tracking-tight">Dark Liquid Glass Windows</h1>
        <p className="mt-3 text-secondary">Etapa 1.7 · Configuração do frontend</p>
      </header>

      <section aria-labelledby="connection-heading" className="rounded-xl bg-surface p-6">
        <h2 id="connection-heading" className="text-xl font-semibold">Comunicação com o Rust</h2>
        <p role="status" className="mt-2 text-secondary">{messages[status]}</p>
        <button
          type="button"
          aria-disabled={status === "pending"}
          onClick={testConnection}
          className="mt-6 cursor-pointer rounded-md bg-primary px-4 py-2.5 font-semibold text-background hover:bg-white focus-visible:outline-2 focus-visible:outline-offset-4 focus-visible:outline-primary aria-disabled:cursor-wait"
        >
          Testar comunicação
        </button>
      </section>
    </main>
  );
}
