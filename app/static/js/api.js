const historicoSql = [];
let aoAtualizarLog = null;

export function registrarObservadorSql(callback) {
  aoAtualizarLog = callback;
}

export function limparHistoricoSql() {
  historicoSql.length = 0;
  if (aoAtualizarLog) {
    aoAtualizarLog(historicoSql);
  }
}

function gravarEntradaSql(metaSql) {
  if (!metaSql) return;
  historicoSql.unshift({
    ...metaSql,
    horario: new Date().toLocaleTimeString("pt-BR"),
  });
  if (historicoSql.length > 60) {
    historicoSql.pop();
  }
  if (aoAtualizarLog) {
    aoAtualizarLog(historicoSql);
  }
}

export class PostgresApiError extends Error {
  constructor(mensagem, sqlstate, statusHttp, metaSql) {
    super(mensagem);
    this.name = "PostgresApiError";
    this.sqlstate = sqlstate || "ERRO";
    this.statusHttp = statusHttp;
    this.metaSql = metaSql || null;
  }
}

export async function requisitarApi(url, opcoes = {}) {
  const config = {
    headers: {
      "Content-Type": "application/json",
      ...(opcoes.headers || {}),
    },
    ...opcoes,
  };

  let resposta;
  try {
    resposta = await fetch(url, config);
  } catch {
    throw new PostgresApiError(
      "Não foi possível comunicar com o servidor da aplicação.",
      "REDE",
      0,
      null
    );
  }

  let corpo = null;
  try {
    corpo = await resposta.json();
  } catch {
    corpo = null;
  }

  if (corpo && corpo.meta_sql) {
    gravarEntradaSql(corpo.meta_sql);
  }

  if (!resposta.ok) {
    const mensagem =
      (corpo && (corpo.erro || corpo.detail)) ||
      `Falha HTTP ${resposta.status} ao processar requisição.`;
    const sqlstate = (corpo && corpo.sqlstate) || String(resposta.status);
    throw new PostgresApiError(
      typeof mensagem === "string" ? mensagem : JSON.stringify(mensagem),
      sqlstate,
      resposta.status,
      corpo ? corpo.meta_sql : null
    );
  }

  return corpo;
}
