"use client";

import { useEffect, useRef, useState } from "react";

// Atualiza todos os painéis de uma vez (só administrador): copia do banco para cada painel e refaz a página, um painel por
// chamada (POST /api/atualizar), para cada um caber no limite de 300 s da Vercel. Assim todas as abas ficam com a mesma data.
// O cron diário (/api/preaquecer) faz o mesmo sozinho; este botão serve para quando ele não rodou ou para antecipar.

type Resultado = { id: string; nome: string; status: "ok" | "aviso" | "erro" | "ocupado"; mensagem: string };
type Painel = { id: string; nome: string };

export function AtualizarPaineisForm({ paineis }: { paineis: Painel[] }) {
  const [rodando, setRodando] = useState(false);
  const [atual, setAtual] = useState<string | null>(null);
  const [resultados, setResultados] = useState<Resultado[]>([]);
  const parar = useRef(false);

  useEffect(() => {
    if (!rodando) return;
    const avisar = (e: BeforeUnloadEvent) => e.preventDefault();
    window.addEventListener("beforeunload", avisar);
    return () => window.removeEventListener("beforeunload", avisar);
  }, [rodando]);

  async function iniciar(e: React.FormEvent) {
    e.preventDefault();
    if (rodando) return;
    parar.current = false;
    setRodando(true);
    setResultados([]);
    const feitos: Resultado[] = [];
    for (const p of paineis) {
      if (parar.current) break;
      setAtual(p.nome);
      let r: Resultado;
      try {
        const resp = await fetch(`/api/atualizar?id=${encodeURIComponent(p.id)}`, { method: "POST", headers: { "X-Painel": "1" } });
        const corpo = (await resp.json().catch(() => ({}))) as { ok?: boolean; atualizou?: boolean; mensagem?: string; avisos?: unknown[] };
        if (!resp.ok || !corpo.ok) {
          r = { id: p.id, nome: p.nome, status: "erro", mensagem: corpo.mensagem || `Falhou (HTTP ${resp.status}).` };
        } else if (corpo.atualizou === false && (corpo.mensagem ?? "").includes("já está sendo atualizado")) {
          r = { id: p.id, nome: p.nome, status: "ocupado", mensagem: corpo.mensagem ?? "" };
        } else {
          const avisos = Array.isArray(corpo.avisos) ? corpo.avisos.length : 0;
          r = { id: p.id, nome: p.nome, status: avisos > 0 ? "aviso" : "ok", mensagem: corpo.mensagem || "Atualizado." };
        }
      } catch {
        r = { id: p.id, nome: p.nome, status: "erro", mensagem: "Sem resposta do servidor." };
      }
      feitos.push(r);
      setResultados([...feitos]);
    }
    setAtual(null);
    setRodando(false);
  }

  const total = paineis.length;
  const pct = total > 0 ? Math.round((100 * resultados.length) / total) : 0;
  const cor = { ok: "var(--ok)", aviso: "var(--warn)", erro: "var(--danger)", ocupado: "inherit" } as const;
  const rotulo = { ok: "ok", aviso: "com aviso", erro: "erro", ocupado: "já em andamento" } as const;

  return (
    <form onSubmit={iniciar} className="toolbar" aria-label="Atualizar todos os painéis">
      <div>
        <span className="toolbar-label">Painéis</span>
        <p className="panel-sub" style={{ marginTop: 4 }}>
          Copia o que já está no banco para todos os painéis, um por vez, para as abas ficarem com a mesma data. Não consulta o Klingo.
        </p>
      </div>

      {rodando ? (
        <button type="button" className="btn" style={{ marginLeft: "auto" }} onClick={() => (parar.current = true)}>
          Parar
        </button>
      ) : (
        <button type="submit" className="btn btn-primary" style={{ marginLeft: "auto" }} disabled={total === 0}>
          Atualizar todos os painéis
        </button>
      )}

      {rodando && (
        <div className="sync-progress">
          <div className="sync-progress-linha">
            <span className="sync-progress-nome">
              <span className="spinner" aria-hidden="true" />
              <span>
                {atual ? `Atualizando ${atual}` : "Começando…"} · {resultados.length} de {total}
              </span>
            </span>
            <strong>{pct}%</strong>
          </div>
          <div
            className="meter"
            data-status="rodando"
            role="progressbar"
            aria-label="Progresso da atualização dos painéis"
            aria-valuemin={0}
            aria-valuemax={100}
            aria-valuenow={pct}
          >
            <span className="meter-fill" style={{ width: `${pct}%` }} />
          </div>
        </div>
      )}

      {resultados.length > 0 && (
        <ul className="panel-sub" role="status" style={{ flexBasis: "100%", margin: 0, paddingLeft: 18 }}>
          {resultados.map((r) => (
            <li key={r.id}>
              <strong>{r.nome}</strong>: <span style={{ color: cor[r.status], fontWeight: 600 }}>{rotulo[r.status]}</span>
              {r.mensagem ? ` · ${r.mensagem}` : ""}
            </li>
          ))}
          {!rodando && resultados.length < total && <li>Interrompido: {total - resultados.length} painel(is) ficaram de fora.</li>}
        </ul>
      )}
    </form>
  );
}
