import Link from "next/link";
import type { ResultadoGrupo, ResultadoItem, ResultadoMes } from "@/lib/metas/calculo";

// Comparação mês a mês das metas: gráfico de evolução e matriz serviço × mês (estilo painel de BI).
// Os meses fechados entram com o resultado final; o mês em andamento entra com a previsão de fechamento
// (ritmo médio por dia útil de hoje), marcada como tal, para dar para comparar sem esperar o mês acabar.
// Só quantidade e porcentagem (as Metas não trazem R$). Server components: SVG simples, sem biblioteca.

const umaCasa = new Intl.NumberFormat("pt-BR", { maximumFractionDigits: 1 });
const inteiro = new Intl.NumberFormat("pt-BR");
const pctTexto = (v: number) => `${umaCasa.format(v)}%`;
const MESES_CURTOS = ["jan", "fev", "mar", "abr", "mai", "jun", "jul", "ago", "set", "out", "nov", "dez"];
const mesCurto = (mes: string) => `${MESES_CURTOS[Number(mes.slice(5)) - 1]}/${mes.slice(2, 4)}`;
const MESES = ["Janeiro", "Fevereiro", "Março", "Abril", "Maio", "Junho", "Julho", "Agosto", "Setembro", "Outubro", "Novembro", "Dezembro"];
const mesLongo = (mes: string) => `${MESES[Number(mes.slice(5)) - 1]}/${mes.slice(0, 4)}`;

/** Um mês para comparar: `andamento` = ainda não fechou, então vale a previsão e não o realizado até agora. */
export type MesHist = { mes: string; resultado: ResultadoMes; andamento: boolean };

// ───────── valores comparáveis ─────────

function valorItem(i: ResultadoItem, andamento: boolean): number | null {
  if (i.meta <= 0) return null;
  if (andamento && i.projecao !== null) return (i.projecao / i.meta) * 100;
  return i.pct;
}

function valorGrupo(g: ResultadoGrupo, andamento: boolean): number | null {
  if (!andamento) return g.pct;
  const itens = g.itens.filter((i) => i.meta > 0);
  const meta = itens.reduce((t, i) => t + i.meta, 0);
  if (!meta) return null;
  return (itens.reduce((t, i) => t + Math.min(i.projecao ?? i.realizado, i.meta), 0) / meta) * 100;
}

function valorGeral(r: ResultadoMes, andamento: boolean): number | null {
  if (!andamento) return r.geral.pct;
  const itens = r.grupos.flatMap((g) => g.itens).filter((i) => i.meta > 0);
  const meta = itens.reduce((t, i) => t + i.meta, 0);
  if (!meta) return null;
  return (itens.reduce((t, i) => t + Math.min(i.projecao ?? i.realizado, i.meta), 0) / meta) * 100;
}

/** % geral em que o período termina: o resultado final se já fechou, ou a previsão pelo ritmo atual. */
export function pctFechamento(r: ResultadoMes): number | null {
  return valorGeral(r, !r.fechado);
}

const nivel = (v: number) => (v >= 100 ? "ok" : v >= 75 ? "atencao" : "atrasado");

// ───────── gráfico: evolução mês a mês ─────────

const L = 640;
const A = 260;
const M = { topo: 14, direita: 16, base: 30, esquerda: 42 };
const SERIES: { id: string; nome: string; valor: (m: MesHist) => number | null }[] = [
  { id: "geral", nome: "Geral", valor: (m) => valorGeral(m.resultado, m.andamento) },
  { id: "csi1", nome: "CSI 1", valor: (m) => { const g = m.resultado.grupos.find((x) => x.id === "csi1"); return g ? valorGrupo(g, m.andamento) : null; } },
  { id: "csi2", nome: "CSI 2", valor: (m) => { const g = m.resultado.grupos.find((x) => x.id === "csi2"); return g ? valorGrupo(g, m.andamento) : null; } },
  { id: "pediatria", nome: "CSI Pediatria", valor: (m) => { const g = m.resultado.grupos.find((x) => x.id === "pediatria"); return g ? valorGrupo(g, m.andamento) : null; } },
];

export function EvolucaoMeses({ meses }: { meses: MesHist[] }) {
  const n = meses.length;
  if (n === 0) return null;
  const temAndamento = meses.some((m) => m.andamento);
  const largura = L - M.esquerda - M.direita;
  const x = (i: number) => M.esquerda + (n <= 1 ? largura / 2 : (i / (n - 1)) * largura);
  const maior = Math.max(100, ...SERIES.flatMap((s) => meses.map((m) => s.valor(m) ?? 0)));
  const max = Math.ceil(maior / 20) * 20;
  const y = (v: number) => M.topo + (1 - Math.min(Math.max(v, 0), max) / max) * (A - M.topo - M.base);
  const ticks = Array.from({ length: max / 20 + 1 }, (_, k) => k * 20);
  const passo = Math.max(1, Math.ceil(n / 8));
  const resumo = meses
    .map((m) => `${mesLongo(m.mes)}${m.andamento ? " (previsão)" : ""}: ${pctTexto(valorGeral(m.resultado, m.andamento) ?? 0)}`)
    .join("; ");
  return (
    <figure className="grafico hist-evolucao">
      <figcaption>
        <b>Evolução mês a mês</b>
        <span>% da meta cumprida em cada mês, no geral e por unidade</span>
      </figcaption>
      <div className="grafico-rolagem" tabIndex={0} role="group" aria-label="Gráfico de cumprimento mês a mês">
        <svg viewBox={`0 0 ${L} ${A}`} role="img" aria-label={`Cumprimento geral das metas por mês. ${resumo}.`}>
          <g className="grafico-grade">
            {ticks.map((v) => (
              <g key={v}>
                <line x1={M.esquerda} x2={L - M.direita} y1={y(v)} y2={y(v)} data-cem={v === 100 ? "" : undefined} />
                <text x={M.esquerda - 6} y={y(v) + 4} textAnchor="end">
                  {v}%
                </text>
              </g>
            ))}
            {meses.map((m, i) =>
              i % passo === 0 || i === n - 1 ? (
                <text key={m.mes} x={x(i)} y={A - 8} textAnchor="middle">
                  {mesCurto(m.mes)}
                  {m.andamento ? "*" : ""}
                </text>
              ) : null
            )}
          </g>
          {SERIES.map((s) => {
            const pts = meses
              .map((m, i) => ({ m, i, v: s.valor(m) }))
              .filter((p): p is { m: MesHist; i: number; v: number } => p.v !== null);
            const fechados = pts.filter((p) => !p.m.andamento);
            const prev = pts.find((p) => p.m.andamento);
            const ultimoFechado = fechados[fechados.length - 1];
            const caminho = (lista: typeof pts) => lista.map((p, k) => `${k ? "L" : "M"}${x(p.i).toFixed(1)} ${y(p.v).toFixed(1)}`).join(" ");
            return (
              <g key={s.id} className="grafico-serie" data-serie={`hist-${s.id}`}>
                {fechados.length > 1 && <path d={caminho(fechados)} fill="none" />}
                {prev && ultimoFechado && <path d={caminho([ultimoFechado, prev])} fill="none" strokeDasharray="5 4" />}
                {pts.map((p) => (
                  <circle
                    key={p.m.mes}
                    cx={x(p.i)}
                    cy={y(p.v)}
                    r={s.id === "geral" ? 4.5 : 3.5}
                    className={p.m.andamento ? "grafico-prev" : undefined}
                  >
                    <title>{`${s.nome} em ${mesLongo(p.m.mes)}${p.m.andamento ? " (previsão)" : ""}: ${pctTexto(p.v)}`}</title>
                  </circle>
                ))}
              </g>
            );
          })}
        </svg>
      </div>
      <div className="grafico-legenda" aria-hidden="true">
        {SERIES.map((s) => (
          <span key={s.id} data-serie={`hist-${s.id}`}>
            {s.nome}
          </span>
        ))}
        <span data-serie="esperado">Tracejada = 100% da meta</span>
      </div>
      {temAndamento && <p className="panel-sub">* Mês em andamento: ponto vazado = previsão pelo ritmo atual, não o resultado final.</p>}
      {n === 1 && <p className="panel-sub">Só há um mês até agora; a linha ganha forma a partir do segundo.</p>}
    </figure>
  );
}

// ───────── matriz: serviço × mês ─────────

function Variacao({ atual, anterior }: { atual: number | null; anterior: number | null }) {
  if (atual === null || anterior === null) return <span className="meta-sep">—</span>;
  const d = atual - anterior;
  if (Math.abs(d) < 0.05) return <span className="matriz-var">= igual</span>;
  return (
    <span className="matriz-var" data-sentido={d > 0 ? "sobe" : "desce"}>
      {d > 0 ? "▲" : "▼"} {umaCasa.format(Math.abs(d))} p.p.
      <span className="sr-only">{d > 0 ? " a mais" : " a menos"}</span>
    </span>
  );
}

export function MatrizMeses({ meses, mesAtivo }: { meses: MesHist[]; mesAtivo: string | null }) {
  if (meses.length === 0) return null;
  const cols = meses.slice(-8);
  const base = cols[cols.length - 1].resultado.grupos;
  const nCols = cols.length;
  const fechadosCols = cols.filter((c) => !c.andamento);

  type Linha = { chave: string; nome: string; tipo: "geral" | "grupo" | "item"; valores: (number | null)[]; detalhes: string[] };
  const linhas: Linha[] = [];
  linhas.push({
    chave: "geral",
    nome: "Geral",
    tipo: "geral",
    valores: cols.map((c) => valorGeral(c.resultado, c.andamento)),
    detalhes: cols.map(() => ""),
  });
  for (const g of base) {
    const grupoEm = (c: MesHist) => c.resultado.grupos.find((x) => x.id === g.id);
    linhas.push({
      chave: g.id,
      nome: g.nome,
      tipo: "grupo",
      valores: cols.map((c) => {
        const gr = grupoEm(c);
        return gr ? valorGrupo(gr, c.andamento) : null;
      }),
      detalhes: cols.map(() => ""),
    });
    for (const it of g.itens) {
      const itemEm = (c: MesHist) => grupoEm(c)?.itens.find((x) => x.id === it.id);
      linhas.push({
        chave: `${g.id}|${it.id}`,
        nome: it.nome,
        tipo: "item",
        valores: cols.map((c) => {
          const i = itemEm(c);
          return i ? valorItem(i, c.andamento) : null;
        }),
        detalhes: cols.map((c) => {
          const i = itemEm(c);
          if (!i || i.meta <= 0) return "";
          return `${inteiro.format(i.realizado)} de ${inteiro.format(i.meta)}${c.andamento && i.projecao !== null ? `, previsão ${inteiro.format(i.projecao)}` : ""}`;
        }),
      });
    }
  }

  return (
    <section className="panel" aria-labelledby="matriz-titulo">
      <div className="panel-head">
        <div>
          <h2 className="panel-title" id="matriz-titulo">
            Comparativo mês a mês
          </h2>
          <p className="panel-sub">
            % da meta de cada serviço em cada mês, com a meta que valia no mês. Verde = meta batida, amarelo = entre 75% e 100%, vermelho = abaixo de 75%.
            Clique no mês para abrir o detalhe dele. Não muda com o período escolhido acima.
          </p>
        </div>
      </div>
      <div className="table-wrap" tabIndex={0} role="region" aria-labelledby="matriz-titulo">
        <table className="table matriz">
          <thead>
            <tr>
              <th scope="col">Serviço</th>
              {cols.map((c) => (
                <th scope="col" key={c.mes} data-ativo={c.mes === mesAtivo ? "" : undefined}>
                  <Link href={`/metas?mes=${c.mes}`} title={`Abrir ${mesLongo(c.mes)}`}>
                    {mesCurto(c.mes)}
                  </Link>
                  {c.andamento && <small>previsão</small>}
                </th>
              ))}
              <th scope="col">Variação</th>
              {fechadosCols.length > 0 && <th scope="col">Média dos fechados</th>}
            </tr>
          </thead>
          <tbody>
            {linhas.map((l) => {
              const validos = l.valores.map((v, i) => ({ v, i })).filter((p): p is { v: number; i: number } => p.v !== null);
              const ultimo = validos[validos.length - 1];
              const anterior = validos[validos.length - 2];
              const mediaBase = l.valores.filter((v, i): v is number => v !== null && !cols[i].andamento);
              const media = mediaBase.length ? mediaBase.reduce((t, v) => t + v, 0) / mediaBase.length : null;
              return (
                <tr key={l.chave} data-tipo={l.tipo}>
                  <th scope="row">{l.nome}</th>
                  {l.valores.map((v, i) => (
                    <td
                      key={cols[i].mes}
                      data-nivel={v === null ? undefined : nivel(v)}
                      data-prev={cols[i].andamento ? "" : undefined}
                      data-ativo={cols[i].mes === mesAtivo ? "" : undefined}
                      title={
                        v === null
                          ? undefined
                          : `${l.nome} em ${mesLongo(cols[i].mes)}${cols[i].andamento ? " (previsão)" : ""}: ${pctTexto(v)}${l.detalhes[i] ? ` (${l.detalhes[i]})` : ""}`
                      }
                    >
                      {v === null ? <span className="meta-sep">—</span> : `${Math.round(v)}%`}
                    </td>
                  ))}
                  <td>
                    <Variacao atual={ultimo?.v ?? null} anterior={anterior?.v ?? null} />
                  </td>
                  {fechadosCols.length > 0 && <td>{media === null ? <span className="meta-sep">—</span> : `${Math.round(media)}%`}</td>}
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      {nCols > 0 && cols.some((c) => c.andamento) && (
        <p className="panel-sub meta-legenda">
          A coluna &ldquo;previsão&rdquo; é o mês em andamento projetado pelo ritmo médio por dia útil até agora; a variação compara o último mês com o anterior.
        </p>
      )}
    </section>
  );
}
