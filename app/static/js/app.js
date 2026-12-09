import {
  limparHistoricoSql,
  PostgresApiError,
  registrarObservadorSql,
  requisitarApi,
} from "./api.js?v=6";

const estado = {
  hojeSp: obterDataLocalIso(0),
  salas: [],
  usuarios: [],
  meses: [],
  idUsuarioSelecionado: null,
};

// ============================================================
// Utilitários
// ============================================================

function escaparHtml(valor) {
  return String(valor ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#039;");
}

function obterDataLocalIso(diasOffset = 0, baseIso = null) {
  const base = baseIso ? new Date(`${baseIso}T12:00:00`) : new Date();
  base.setDate(base.getDate() + diasOffset);
  const ano = base.getFullYear();
  const mes = String(base.getMonth() + 1).padStart(2, "0");
  const dia = String(base.getDate()).padStart(2, "0");
  return `${ano}-${mes}-${dia}`;
}

function formatarDataBr(isoDate) {
  if (!isoDate) return "-";
  const partes = String(isoDate).slice(0, 10).split("-");
  if (partes.length !== 3) return isoDate;
  return `${partes[2]}/${partes[1]}/${partes[0]}`;
}

function encontrarSala(idSala) {
  return estado.salas.find((s) => s.id_sala === Number(idSala)) || null;
}

// ============================================================
// Alertas de Retorno
// ============================================================

function limparAlerta() {
  const container = document.getElementById("pg-alert-container");
  container.classList.add("hidden");
  container.innerHTML = "";
}

function exibirAlerta(tipo, mensagem) {
  const container = document.getElementById("pg-alert-container");
  const ehErro = tipo === "erro";

  container.innerHTML = `
    <div class="pg-alert ${ehErro ? "pg-alert-error" : "pg-alert-success"}">
      <p class="pg-alert-title">${escaparHtml(mensagem)}</p>
      <button type="button" class="pg-alert-close" aria-label="Fechar alerta">✕</button>
    </div>
  `;
  container.classList.remove("hidden");
  container.querySelector(".pg-alert-close").addEventListener("click", limparAlerta);
}

function tratarErro(erro, contextoPadrao = "Não foi possível concluir a operação.") {
  if (erro instanceof PostgresApiError) {
    exibirAlerta("erro", erro.message);
  } else {
    exibirAlerta("erro", erro?.message || contextoPadrao);
  }
}

// ============================================================
// Console SQL Retrátil
// ============================================================

function renderizarHistoricoSql(lista) {
  const badge = document.getElementById("sql-count-badge");
  const container = document.getElementById("sql-log-list");
  badge.textContent = String(lista.length);

  if (!lista.length) {
    container.innerHTML = `<p class="sql-empty">Nenhum comando SQL registrado ainda.</p>`;
    return;
  }

  container.innerHTML = lista
    .map((item) => {
      const tagStatus = item.sucesso
        ? `<span class="sql-tag sql-tag-ok">OK • ${item.duracao_ms} ms</span>`
        : `<span class="sql-tag sql-tag-err">SQLSTATE ${escaparHtml(item.sqlstate)} • ${item.duracao_ms} ms</span>`;

      const paramsTexto =
        item.parametros && item.parametros.length
          ? `<div class="sql-params">Parâmetros: ${escaparHtml(JSON.stringify(item.parametros))}</div>`
          : "";

      const erroTexto =
        !item.sucesso && item.erro
          ? `<div class="sql-err-msg">↳ ${escaparHtml(item.erro)}</div>`
          : "";

      return `
        <div class="sql-entry ${item.sucesso ? "" : "sql-entry-error"}">
          <div class="sql-entry-head">
            <div class="sql-entry-badges">
              <strong>${escaparHtml(item.operacao)}</strong>
              <span class="sql-tag">role: ${escaparHtml(item.role)}</span>
            </div>
            <div class="sql-entry-badges">
              ${tagStatus}
              <span style="color:#64748b;font-size:0.74rem;">${escaparHtml(item.horario)}</span>
            </div>
          </div>
          <pre class="sql-code">${escaparHtml(item.comando_sql)}</pre>
          ${paramsTexto}
          ${erroTexto}
        </div>
      `;
    })
    .join("");
}

function inicializarConsoleSql() {
  registrarObservadorSql(renderizarHistoricoSql);

  const drawer = document.getElementById("sql-drawer");
  const btnToggle = document.getElementById("toggle-sql-drawer");
  const btnClose = document.getElementById("close-sql-drawer");
  const btnClear = document.getElementById("clear-sql-log");

  const alternar = (forcarAberto = null) => {
    const abrir = forcarAberto !== null ? forcarAberto : drawer.classList.contains("hidden");
    drawer.classList.toggle("hidden", !abrir);
    btnToggle.setAttribute("aria-expanded", String(abrir));
  };

  btnToggle.addEventListener("click", () => alternar());
  btnClose.addEventListener("click", () => alternar(false));
  btnClear.addEventListener("click", () => limparHistoricoSql());
}

// ============================================================
// Navegação entre Abas
// ============================================================

function ativarAba(tabId) {
  limparAlerta();
  document.querySelectorAll(".tab-btn").forEach((btn) => {
    btn.classList.toggle("active", btn.dataset.tab === tabId);
  });
  document.querySelectorAll(".tab-panel").forEach((panel) => {
    panel.classList.toggle("active", panel.id === tabId);
  });
}

function inicializarAbas() {
  document.querySelectorAll(".tab-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      const destino = btn.dataset.tab;
      ativarAba(destino);
      if (destino === "tab-agenda") {
        carregarAgendaDia();
      } else if (destino === "tab-cancelar") {
        carregarReservasUsuario();
      } else if (destino === "tab-ocupacao") {
        carregarRelatorioOcupacao();
      }
    });
  });
}

// ============================================================
// População de Seletores
// ============================================================

function popularSelectSalas(selectEl, idSelecionado = null) {
  selectEl.innerHTML = estado.salas
    .map(
      (s) => `
        <option value="${s.id_sala}" ${Number(idSelecionado) === s.id_sala ? "selected" : ""}>
          ${escaparHtml(s.codigo_sala)} — ${escaparHtml(s.tipo_sala)} (cap. ${s.capacidade})
        </option>
      `
    )
    .join("");
}

function popularSelectUsuarios(selectEl, idSelecionado = null) {
  const alunos = estado.usuarios.filter((u) => u.tipo_usuario === "ALUNO");
  const professores = estado.usuarios.filter((u) => u.tipo_usuario === "PROFESSOR");

  const renderGrupo = (lista) =>
    lista
      .map(
        (u) => `
          <option value="${u.id_usuario}" ${Number(idSelecionado) === u.id_usuario ? "selected" : ""}>
            ${escaparHtml(u.nome_usuario)} (${escaparHtml(u.matricula)})
          </option>
        `
      )
      .join("");

  selectEl.innerHTML = `
    <optgroup label="Alunos">
      ${renderGrupo(alunos)}
    </optgroup>
    <optgroup label="Professores">
      ${renderGrupo(professores)}
    </optgroup>
  `;
}

function sincronizarUsuarioPrincipal(novoIdUsuario) {
  estado.idUsuarioSelecionado = Number(novoIdUsuario);
  const criarSelect = document.getElementById("criar-usuario-select");
  const reservasSelect = document.getElementById("reservas-usuario-select");
  if (criarSelect && Number(criarSelect.value) !== estado.idUsuarioSelecionado) {
    criarSelect.value = String(estado.idUsuarioSelecionado);
  }
  if (reservasSelect && Number(reservasSelect.value) !== estado.idUsuarioSelecionado) {
    reservasSelect.value = String(estado.idUsuarioSelecionado);
  }
}

// ============================================================
// 1 — Agenda do Dia
// ============================================================

async function carregarAgendaDia() {
  const idSala = Number(document.getElementById("agenda-sala-select").value);
  const data = document.getElementById("agenda-data-input").value;
  if (!idSala || !data) return;

  try {
    const resp = await requisitarApi(
      `/api/agenda?id_sala=${encodeURIComponent(idSala)}&data=${encodeURIComponent(data)}`
    );
    renderizarAgendaDia(idSala, data, resp.dados || []);
  } catch (erro) {
    tratarErro(erro, "Falha ao consultar agenda.");
  }
}

function renderizarAgendaDia(idSala, dataIso, reservas) {
  const sala = encontrarSala(idSala);

  const strip = document.getElementById("agenda-summary-strip");
  strip.innerHTML = `
    <div style="display:flex;align-items:center;gap:0.65rem;flex-wrap:wrap;">
      <strong style="font-size:1rem;">${escaparHtml(sala ? sala.codigo_sala : `Sala #${idSala}`)}</strong>
      ${sala ? `<span class="badge badge-info">${escaparHtml(sala.tipo_sala)}</span>` : ""}
      ${sala ? `<span class="badge badge-neutral">Capacidade: ${sala.capacidade}</span>` : ""}
      <span class="badge badge-neutral">Data: ${formatarDataBr(dataIso)}</span>
    </div>
    <div>
      <span class="badge ${reservas.length ? "badge-warning" : "badge-success"}">
        ${reservas.length} ${reservas.length === 1 ? "reserva ativa" : "reservas ativas"}
      </span>
    </div>
  `;

  document.getElementById("agenda-rows-count").textContent = `${reservas.length} ${
    reservas.length === 1 ? "reserva" : "reservas"
  }`;

  const tbody = document.getElementById("agenda-table-body");
  if (!reservas.length) {
    tbody.innerHTML = `
      <tr>
        <td colspan="7" class="empty-cell">
          Nenhuma reserva ativa encontrada para esta sala em ${formatarDataBr(dataIso)}.
        </td>
      </tr>
    `;
    return;
  }

  tbody.innerHTML = reservas
    .map(
      (r) => `
        <tr>
          <td class="mono">#${r.id_reserva}</td>
          <td><strong>${escaparHtml(r.codigo_sala)}</strong></td>
          <td>${formatarDataBr(r.data_reserva)}</td>
          <td class="mono">${escaparHtml(r.hora_inicio)} – ${escaparHtml(r.hora_fim)}</td>
          <td>${r.duracao_horas}h</td>
          <td>${escaparHtml(r.nome_usuario)}</td>
          <td>
            <span class="badge ${r.tipo_usuario === "PROFESSOR" ? "badge-accent" : "badge-neutral"}">
              ${escaparHtml(r.tipo_usuario)}
            </span>
          </td>
        </tr>
      `
    )
    .join("");
}

// ============================================================
// 2 — Nova Reserva
// ============================================================

async function submeterNovaReserva(evento) {
  evento.preventDefault();

  const idUsuario = Number(document.getElementById("criar-usuario-select").value);
  const idSala = Number(document.getElementById("criar-sala-select").value);
  const dataIni = document.getElementById("criar-data-inicio").value;
  const horaIni = document.getElementById("criar-hora-inicio").value;
  const dataFim = document.getElementById("criar-data-fim").value;
  const horaFim = document.getElementById("criar-hora-fim").value;
  const qtdRaw = document.getElementById("criar-qtd-pessoas").value;

  const dataInicioStr = dataIni && horaIni ? `${dataIni} ${horaIni}` : "";
  const dataFimStr = dataFim && horaFim ? `${dataFim} ${horaFim}` : "";
  const qtdPessoas = qtdRaw === "" ? null : Number(qtdRaw);

  try {
    const resp = await requisitarApi("/api/reservas", {
      method: "POST",
      body: JSON.stringify({
        id_usuario: idUsuario || null,
        id_sala: idSala || null,
        data_inicio: dataInicioStr,
        data_fim: dataFimStr,
        qtd_pessoas: qtdPessoas,
      }),
    });

    exibirAlerta("sucesso", resp.dados.mensagem);

    if (idSala && dataIni) {
      document.getElementById("agenda-sala-select").value = String(idSala);
      document.getElementById("agenda-data-input").value = dataIni;
      await carregarAgendaDia();
    }
    await carregarReservasUsuario();
  } catch (erro) {
    tratarErro(erro);
  }
}

// ============================================================
// 3 — Cancelar Reserva
// ============================================================

async function carregarReservasUsuario() {
  const selectUsuario = document.getElementById("reservas-usuario-select");
  const selectFiltro = document.getElementById("reservas-filtro-select");
  const idUsuario = Number(selectUsuario.value);
  const filtro = selectFiltro.value || "futuras_ativas";
  if (!idUsuario) return;

  try {
    const resp = await requisitarApi(
      `/api/usuarios/${encodeURIComponent(idUsuario)}/reservas?filtro=${encodeURIComponent(
        filtro
      )}&limite=50`
    );
    renderizarReservasUsuario(resp.dados.reservas || [], idUsuario);
  } catch (erro) {
    tratarErro(erro, "Falha ao consultar reservas do usuário.");
  }
}

function renderizarReservasUsuario(reservas, idUsuarioLista) {
  const tbody = document.getElementById("usuario-reservas-tbody");
  if (!reservas.length) {
    tbody.innerHTML = `
      <tr>
        <td colspan="6" class="empty-cell">Nenhuma reserva encontrada para o filtro selecionado.</td>
      </tr>
    `;
    return;
  }

  tbody.innerHTML = reservas
    .map((r) => {
      const ehAtiva = r.status === "ATIVA";
      return `
        <tr>
          <td class="mono">#${r.id_reserva}</td>
          <td>
            <strong>${escaparHtml(r.codigo_sala)}</strong>
            <small style="color:var(--text-muted);display:block;">${escaparHtml(r.tipo_sala)}</small>
          </td>
          <td>${formatarDataBr(r.data_reserva)}</td>
          <td class="mono">${escaparHtml(r.hora_inicio)} – ${escaparHtml(r.hora_fim)} (${r.duracao_horas}h)</td>
          <td>
            <span class="badge ${ehAtiva ? "badge-success" : "badge-danger"}">
              ${escaparHtml(r.status)}
            </span>
          </td>
          <td class="text-right">
            ${
              ehAtiva
                ? `<button type="button" class="btn btn-subtle-danger btn-sm js-cancelar-usuario" data-id-reserva="${r.id_reserva}">Cancelar</button>`
                : `<span style="color:var(--text-muted);">—</span>`
            }
          </td>
        </tr>
      `;
    })
    .join("");

  tbody.querySelectorAll(".js-cancelar-usuario").forEach((btn) => {
    btn.addEventListener("click", () => {
      executarCancelamento(Number(btn.dataset.idReserva), idUsuarioLista);
    });
  });
}

async function executarCancelamento(idReserva, idUsuarioSolicitante) {
  try {
    const resp = await requisitarApi(
      `/api/reservas/${encodeURIComponent(idReserva)}/cancelar`,
      {
        method: "POST",
        body: JSON.stringify({
          id_usuario: idUsuarioSolicitante ? Number(idUsuarioSolicitante) : null,
        }),
      }
    );

    exibirAlerta("sucesso", resp.dados.mensagem);

    await carregarAgendaDia();
    await carregarReservasUsuario();
  } catch (erro) {
    tratarErro(erro);
  }
}

// ============================================================
// 4 — Ocupação Mensal
// ============================================================

async function carregarRelatorioOcupacao() {
  const mes = document.getElementById("ocupacao-mes-select").value;
  const tipoSala = document.getElementById("ocupacao-tipo-select").value;
  if (!mes) return;

  const params = new URLSearchParams({ mes });
  if (tipoSala) params.set("tipo_sala", tipoSala);

  try {
    const resp = await requisitarApi(`/api/ocupacao?${params.toString()}`);
    renderizarRelatorioOcupacao(mes, resp.dados || []);
  } catch (erro) {
    tratarErro(erro, "Falha ao consultar relatório de ocupação.");
  }
}

function renderizarRelatorioOcupacao(mes, linhas) {
  const tbody = document.getElementById("ocupacao-table-body");
  if (!linhas.length) {
    tbody.innerHTML = `
      <tr>
        <td colspan="6" class="empty-cell">Nenhum registro encontrado para ${escaparHtml(mes)}.</td>
      </tr>
    `;
    return;
  }

  tbody.innerHTML = linhas
    .map((r) => {
      const pct = Number(r.taxa_ocupacao_pct || 0);
      const largura = Math.min(100, Math.max(0, pct));
      const classeBarra = pct === 0 ? "occ-zero" : pct >= 55 ? "occ-high" : "";

      return `
        <tr>
          <td><strong>${escaparHtml(r.codigo_sala)}</strong></td>
          <td>
            <span class="badge ${r.tipo_sala === "LABORATORIO" ? "badge-info" : "badge-neutral"}">
              ${escaparHtml(r.tipo_sala)}
            </span>
          </td>
          <td>${r.capacidade}</td>
          <td class="mono">${r.total_reservas}</td>
          <td class="mono">${Number(r.horas_ocupadas).toFixed(1)}h / ${Number(r.horas_disponiveis).toFixed(0)}h</td>
          <td class="occ-cell">
            <div class="occ-row">
              <div class="occ-bar-track">
                <div class="occ-bar-fill ${classeBarra}" style="width:${largura}%"></div>
              </div>
              <span class="occ-pct">${pct.toFixed(2)}%</span>
            </div>
          </td>
        </tr>
      `;
    })
    .join("");
}

async function consultarTaxaIndividual(idSala, mes) {
  const box = document.getElementById("realtime-result-box");
  try {
    const resp = await requisitarApi(
      `/api/ocupacao/tempo-real?id_sala=${encodeURIComponent(idSala)}&mes=${encodeURIComponent(mes)}`
    );
    const sala = encontrarSala(idSala);
    const pct = Number(resp.dados.taxa_ocupacao_pct);

    box.innerHTML = `
      <div style="font-size:0.84rem;color:var(--text-secondary);">
        <strong>${escaparHtml(sala ? sala.codigo_sala : `Sala #${idSala}`)}</strong> • ${escaparHtml(mes)}
      </div>
      <div style="font-size:1.6rem;font-weight:800;margin-top:0.25rem;" class="mono">
        ${pct.toFixed(2)}%
      </div>
    `;
    box.classList.remove("hidden");
  } catch (erro) {
    box.classList.add("hidden");
    tratarErro(erro);
  }
}

// ============================================================
// Tema Visual (Tema Anime Girls / Tema One Piece)
// ============================================================

function inicializarTema() {
  const chaveStorage = "reservas_tema";
  const btn = document.getElementById("toggle-theme-btn");
  const label = document.getElementById("theme-btn-label");

  const aplicarTema = (tema) => {
    const ehOnePiece = tema === "one-piece";
    document.body.classList.add("theme-anime");
    document.body.classList.toggle("theme-anime-girls", !ehOnePiece);
    document.body.classList.toggle("theme-one-piece", ehOnePiece);
    if (label) {
      label.textContent = ehOnePiece ? "Tema One Piece" : "Tema Anime Girls";
    }
  };

  const salvo = localStorage.getItem(chaveStorage);
  let temaAtual =
    salvo === "anime-girls" || salvo === "one-piece" ? salvo : "one-piece";
  localStorage.setItem(chaveStorage, temaAtual);
  aplicarTema(temaAtual);

  if (btn) {
    btn.addEventListener("click", () => {
      temaAtual = temaAtual === "one-piece" ? "anime-girls" : "one-piece";
      localStorage.setItem(chaveStorage, temaAtual);
      aplicarTema(temaAtual);
    });
  }
}

// ============================================================
// Inicialização
// ============================================================

async function inicializarAplicacao() {
  inicializarTema();
  inicializarConsoleSql();
  inicializarAbas();

  const badgeStatus = document.getElementById("db-status-badge");
  const textoStatus = document.getElementById("db-status-text");

  try {
    const health = await requisitarApi("/api/health");
    const info = health.dados;
    estado.hojeSp = info.hoje_sp || estado.hojeSp;

    badgeStatus.className = "status-badge status-ok";
    textoStatus.textContent = "Conectado";

    const cat = await requisitarApi("/api/catalogo");
    estado.salas = cat.dados.salas || [];
    estado.usuarios = cat.dados.usuarios || [];
    estado.meses = cat.dados.meses || [];
    if (cat.dados.hoje_sp) {
      estado.hojeSp = cat.dados.hoje_sp;
    }

    popularSelectSalas(document.getElementById("agenda-sala-select"));
    popularSelectSalas(document.getElementById("criar-sala-select"));
    popularSelectSalas(document.getElementById("realtime-sala-select"));

    const usuarioPadrao =
      estado.usuarios.find((u) => u.matricula === "ALU2026001") || estado.usuarios[0];
    const idInicial = usuarioPadrao ? usuarioPadrao.id_usuario : null;

    popularSelectUsuarios(document.getElementById("criar-usuario-select"), idInicial);
    popularSelectUsuarios(document.getElementById("reservas-usuario-select"), idInicial);
    popularSelectUsuarios(document.getElementById("cancelar-id-usuario"), idInicial);
    if (idInicial) {
      sincronizarUsuarioPrincipal(idInicial);
    }

    const amanha = obterDataLocalIso(1, estado.hojeSp);
    document.getElementById("agenda-data-input").value = amanha;
    document.getElementById("criar-data-inicio").value = amanha;
    document.getElementById("criar-data-fim").value = amanha;

    const selectMes = document.getElementById("ocupacao-mes-select");
    const mesAtualPrefixo = estado.hojeSp.slice(0, 7);
    const mesFechadoPadrao =
      estado.meses.find((m) => m < mesAtualPrefixo) || estado.meses[0] || mesAtualPrefixo;

    selectMes.innerHTML = estado.meses
      .map(
        (m) =>
          `<option value="${escaparHtml(m)}" ${m === mesFechadoPadrao ? "selected" : ""}>${escaparHtml(m)}</option>`
      )
      .join("");
    document.getElementById("realtime-mes-input").value = mesFechadoPadrao;

    await carregarAgendaDia();
  } catch (erro) {
    badgeStatus.className = "status-badge status-error";
    textoStatus.textContent = "Sem conexão";
    tratarErro(erro, "Não foi possível conectar ao banco de dados.");
  }

  // Eventos Aba 1 (Agenda)
  document.getElementById("form-filtro-agenda").addEventListener("submit", (e) => {
    e.preventDefault();
    carregarAgendaDia();
  });

  document.getElementById("agenda-sala-select").addEventListener("change", carregarAgendaDia);
  document.getElementById("agenda-data-input").addEventListener("change", carregarAgendaDia);

  // Eventos Aba 2 (Nova Reserva)
  document.getElementById("criar-usuario-select").addEventListener("change", (e) => {
    sincronizarUsuarioPrincipal(e.target.value);
  });

  document.getElementById("criar-data-inicio").addEventListener("change", (e) => {
    document.getElementById("criar-data-fim").value = e.target.value;
  });

  document.getElementById("form-criar-reserva").addEventListener("submit", submeterNovaReserva);

  // Eventos Aba 3 (Cancelar Reserva)
  document.getElementById("form-filtro-reservas-usuario").addEventListener("submit", (e) => {
    e.preventDefault();
    carregarReservasUsuario();
  });

  document.getElementById("reservas-usuario-select").addEventListener("change", (e) => {
    sincronizarUsuarioPrincipal(e.target.value);
    carregarReservasUsuario();
  });

  document.getElementById("reservas-filtro-select").addEventListener("change", carregarReservasUsuario);

  document.getElementById("form-cancelar-manual").addEventListener("submit", (e) => {
    e.preventDefault();
    const rawId = document.getElementById("cancelar-id-reserva").value.trim();
    const idReserva = rawId === "" ? 0 : Number(rawId);
    const idUsuario = Number(document.getElementById("cancelar-id-usuario").value);
    executarCancelamento(idReserva, idUsuario);
  });

  // Eventos Aba 4 (Ocupação Mensal)
  document.getElementById("form-filtro-ocupacao").addEventListener("submit", (e) => {
    e.preventDefault();
    carregarRelatorioOcupacao();
  });

  document.getElementById("ocupacao-mes-select").addEventListener("change", (e) => {
    document.getElementById("realtime-mes-input").value = e.target.value;
    carregarRelatorioOcupacao();
  });

  document.getElementById("ocupacao-tipo-select").addEventListener("change", carregarRelatorioOcupacao);

  document.getElementById("form-taxa-realtime").addEventListener("submit", (e) => {
    e.preventDefault();
    const idSala = Number(document.getElementById("realtime-sala-select").value);
    const mes = document.getElementById("realtime-mes-input").value.trim();
    consultarTaxaIndividual(idSala, mes);
  });
}

document.addEventListener("DOMContentLoaded", inicializarAplicacao);
