import {
  limparHistoricoSql,
  PostgresApiError,
  registrarObservadorSql,
  requisitarApi,
} from "./api.js";

const BLOCOS_EXPEDIENTE = [
  { inicio: "08:00", fim: "10:00", hIni: 8, hFim: 10 },
  { inicio: "10:00", fim: "12:00", hIni: 10, hFim: 12 },
  { inicio: "12:00", fim: "14:00", hIni: 12, hFim: 14 },
  { inicio: "14:00", fim: "16:00", hIni: 14, hFim: 16 },
  { inicio: "16:00", fim: "18:00", hIni: 16, hFim: 18 },
  { inicio: "18:00", fim: "20:00", hIni: 18, hFim: 20 },
  { inicio: "20:00", fim: "22:00", hIni: 20, hFim: 22 },
];

const estado = {
  hojeSp: obterDataLocalIso(0),
  salas: [],
  usuarios: [],
  meses: [],
  idUsuarioAtivo: null,
  filtroReservasUsuario: "futuras_ativas",
};

// ============================================================
// Utilitários de Data e Escapamento HTML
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

function horaParaMinutos(hhmm) {
  const [h, m] = String(hhmm || "00:00").split(":").map(Number);
  return h * 60 + (m || 0);
}

function encontrarSala(idSala) {
  return estado.salas.find((s) => s.id_sala === Number(idSala)) || null;
}

function encontrarUsuario(idUsuario) {
  return estado.usuarios.find((u) => u.id_usuario === Number(idUsuario)) || null;
}

// ============================================================
// Alertas do PostgreSQL (Sucesso e RAISE EXCEPTION)
// ============================================================

function exibirAlertaPostgres({ tipo, titulo, mensagem, sqlstate, objetoBanco, comandoSql }) {
  const container = document.getElementById("pg-alert-container");
  const ehErro = tipo === "erro";

  const badgesHtml = ehErro
    ? `
      <span class="badge badge-danger">PostgreSQL RAISE EXCEPTION</span>
      <span class="badge badge-warning mono">SQLSTATE ${escaparHtml(sqlstate || "P0001")}</span>
      ${objetoBanco ? `<span class="badge badge-neutral mono">${escaparHtml(objetoBanco)}</span>` : ""}
    `
    : `
      <span class="badge badge-success">Transação Confirmada no PostgreSQL</span>
      ${objetoBanco ? `<span class="badge badge-neutral mono">${escaparHtml(objetoBanco)}</span>` : ""}
    `;

  const sqlHtml = comandoSql
    ? `<div class="pg-alert-sql">${escaparHtml(comandoSql)}</div>`
    : "";

  container.innerHTML = `
    <div class="pg-alert ${ehErro ? "pg-alert-error" : "pg-alert-success"}">
      <div>
        <div class="pg-alert-meta">${badgesHtml}</div>
        <p class="pg-alert-title">${escaparHtml(titulo || mensagem)}</p>
        ${titulo && mensagem && titulo !== mensagem ? `<p style="margin:0.25rem 0 0;font-size:0.9rem;">${escaparHtml(mensagem)}</p>` : ""}
        ${sqlHtml}
      </div>
      <button type="button" class="pg-alert-close" aria-label="Fechar alerta">✕</button>
    </div>
  `;
  container.classList.remove("hidden");
  container.querySelector(".pg-alert-close").addEventListener("click", () => {
    container.classList.add("hidden");
  });
}

function tratarErroNaTela(erro, contextoPadrao = "Operação rejeitada pelo PostgreSQL") {
  if (erro instanceof PostgresApiError) {
    exibirAlertaPostgres({
      tipo: "erro",
      titulo: erro.message,
      mensagem: null,
      sqlstate: erro.sqlstate,
      objetoBanco: erro.metaSql ? erro.metaSql.objeto_banco : null,
      comandoSql: erro.metaSql ? erro.metaSql.comando_sql : null,
    });
  } else {
    exibirAlertaPostgres({
      tipo: "erro",
      titulo: contextoPadrao,
      mensagem: erro.message || String(erro),
      sqlstate: "ERRO",
    });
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
          ? `<div class="sql-params">Parâmetros (%s): ${escaparHtml(JSON.stringify(item.parametros))}</div>`
          : "";

      const erroTexto =
        !item.sucesso && item.erro
          ? `<div class="sql-err-msg">↳ RAISE EXCEPTION: ${escaparHtml(item.erro)}</div>`
          : "";

      return `
        <div class="sql-entry ${item.sucesso ? "" : "sql-entry-error"}">
          <div class="sql-entry-head">
            <div class="sql-entry-badges">
              <strong>${escaparHtml(item.operacao)}</strong>
              <span class="sql-tag">${escaparHtml(item.objeto_banco)}</span>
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
      if (destino === "tab-cancelar") {
        carregarReservasUsuario();
      } else if (destino === "tab-ocupacao") {
        carregarRelatorioOcupacao();
      }
    });
  });
}

// ============================================================
// População de Seletores (Catálogo via Views)
// ============================================================

function popularSelectSalas(selectEl, idSelecionado = null) {
  selectEl.innerHTML = estado.salas
    .map(
      (s) => `
        <option value="${s.id_sala}" ${Number(idSelecionado) === s.id_sala ? "selected" : ""}>
          ${escaparHtml(s.codigo_sala)} — ${s.tipo_sala} (cap. ${s.capacidade})
        </option>
      `
    )
    .join("");
}

function popularSelectUsuarios(selectEl, idSelecionado = null) {
  const professores = estado.usuarios.filter((u) => u.tipo_usuario === "PROFESSOR");
  const alunos = estado.usuarios.filter((u) => u.tipo_usuario === "ALUNO");

  const renderGrupo = (lista) =>
    lista
      .map(
        (u) => `
          <option value="${u.id_usuario}" ${Number(idSelecionado) === u.id_usuario ? "selected" : ""}>
            ${escaparHtml(u.nome_usuario)} (${escaparHtml(u.matricula)} • ${u.tipo_usuario})
          </option>
        `
      )
      .join("");

  selectEl.innerHTML = `
    <optgroup label="Alunos (limite no banco: 3 futuras)">
      ${renderGrupo(alunos)}
    </optgroup>
    <optgroup label="Professores (limite no banco: 5 futuras)">
      ${renderGrupo(professores)}
    </optgroup>
  `;
}

function sincronizarUsuarioAtivo(novoIdUsuario) {
  estado.idUsuarioAtivo = Number(novoIdUsuario);
  const idsSelect = ["active-user-select", "criar-usuario-select", "cancelar-id-usuario"];
  idsSelect.forEach((id) => {
    const el = document.getElementById(id);
    if (el && Number(el.value) !== estado.idUsuarioAtivo) {
      el.value = String(estado.idUsuarioAtivo);
    }
  });
}

function atualizarDicaCapacidadeSala() {
  const sala = encontrarSala(document.getElementById("criar-sala-select").value);
  const hint = document.getElementById("criar-sala-hint");
  if (sala) {
    hint.textContent = `Referência do catálogo: ${sala.codigo_sala} comporta até ${sala.capacidade} pessoas (validado apenas no PostgreSQL).`;
  }
}

// ============================================================
// Funcionalidade 1 — Agenda Diária da Sala (v_agenda_dia)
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
    tratarErroNaTela(erro, "Falha ao consultar v_agenda_dia");
  }
}

function renderizarAgendaDia(idSala, dataIso, reservas) {
  const sala = encontrarSala(idSala);
  const horasOcupadas = reservas.reduce((acc, r) => acc + Number(r.duracao_horas || 0), 0);

  // 1. Faixa de resumo
  const strip = document.getElementById("agenda-summary-strip");
  strip.innerHTML = `
    <div style="display:flex;align-items:center;gap:0.65rem;flex-wrap:wrap;">
      <strong style="font-size:1.02rem;">${escaparHtml(sala ? sala.codigo_sala : `Sala #${idSala}`)}</strong>
      ${sala ? `<span class="badge badge-info">${escaparHtml(sala.tipo_sala)}</span>` : ""}
      ${sala ? `<span class="badge badge-neutral">Capacidade: ${sala.capacidade} lugares</span>` : ""}
      <span class="badge badge-neutral">Data: ${formatarDataBr(dataIso)}</span>
    </div>
    <div style="display:flex;align-items:center;gap:0.65rem;flex-wrap:wrap;">
      <span class="badge ${reservas.length ? "badge-warning" : "badge-success"}">
        ${reservas.length} reserva(s) ativa(s)
      </span>
      <span class="badge badge-neutral mono">${horasOcupadas}h / 14h ocupadas no dia</span>
    </div>
  `;

  // 2. Grade dos 7 blocos de 2h (08:00 às 22:00)
  const grid = document.getElementById("agenda-slots-grid");
  grid.innerHTML = BLOCOS_EXPEDIENTE.map((bloco) => {
    const iniMin = bloco.hIni * 60;
    const fimMin = bloco.hFim * 60;

    // Intervalo semiaberto [inicio, fim): sobrepõe se r.ini < bloco.fim e r.fim > bloco.ini
    const reservaConflitante = reservas.find((r) => {
      const rIni = horaParaMinutos(r.hora_inicio);
      const rFim = horaParaMinutos(r.hora_fim);
      return rIni < fimMin && rFim > iniMin;
    });

    if (!reservaConflitante) {
      return `
        <div class="slot-card slot-free">
          <div class="slot-top">
            <span class="slot-time">${bloco.inicio} – ${bloco.fim}</span>
            <span class="badge badge-success">LIVRE</span>
          </div>
          <div class="slot-body">
            Bloco disponível para agendamento em <code>${escaparHtml(sala ? sala.codigo_sala : "")}</code>.
          </div>
          <div class="slot-actions">
            <button
              type="button"
              class="btn btn-primary btn-sm js-preencher-reserva"
              data-sala="${idSala}"
              data-data="${escaparHtml(dataIso)}"
              data-inicio="${bloco.inicio}"
              data-fim="${bloco.fim}"
            >
              + Reservar este bloco
            </button>
          </div>
        </div>
      `;
    }

    const ehMinha = reservaConflitante.id_usuario === estado.idUsuarioAtivo;
    return `
      <div class="slot-card ${ehMinha ? "slot-mine" : "slot-occupied"}">
        <div class="slot-top">
          <span class="slot-time">${bloco.inicio} – ${bloco.fim}</span>
          <span class="badge ${ehMinha ? "badge-info" : "badge-warning"}">
            OCUPADO • #${reservaConflitante.id_reserva}
          </span>
        </div>
        <div class="slot-body">
          <strong>${escaparHtml(reservaConflitante.nome_usuario)}</strong>
          <span>
            ${escaparHtml(reservaConflitante.tipo_usuario)} •
            Reserva <code>${escaparHtml(reservaConflitante.hora_inicio)}–${escaparHtml(reservaConflitante.hora_fim)}</code>
            (${reservaConflitante.duracao_horas}h)
          </span>
        </div>
        <div class="slot-actions">
          <button
            type="button"
            class="btn btn-outline btn-sm js-preencher-reserva"
            data-sala="${idSala}"
            data-data="${escaparHtml(dataIso)}"
            data-inicio="${bloco.inicio}"
            data-fim="${bloco.fim}"
            title="Preenche este horário já ocupado para demonstrar o bloqueio GiST 23P01 no banco"
          >
            Testar Conflito
          </button>
          <button
            type="button"
            class="btn btn-subtle-danger btn-sm js-cancelar-rapido"
            data-id-reserva="${reservaConflitante.id_reserva}"
          >
            Cancelar (#${reservaConflitante.id_reserva})
          </button>
        </div>
      </div>
    `;
  }).join("");

  // 3. Tabela de linhas de v_agenda_dia
  document.getElementById("agenda-rows-count").textContent = `${reservas.length} registro(s)`;
  const tbody = document.getElementById("agenda-table-body");

  if (!reservas.length) {
    tbody.innerHTML = `
      <tr>
        <td colspan="8" class="empty-cell">
          Nenhuma reserva ativa em <code>v_agenda_dia</code> para este espaço em ${formatarDataBr(dataIso)}.
        </td>
      </tr>
    `;
  } else {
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
            <td class="text-right">
              <button
                type="button"
                class="btn btn-subtle-danger btn-sm js-cancelar-rapido"
                data-id-reserva="${r.id_reserva}"
              >
                Cancelar
              </button>
            </td>
          </tr>
        `
      )
      .join("");
  }

  // Eventos delegados dos botões da grade e tabela
  document.querySelectorAll(".js-preencher-reserva").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.getElementById("criar-sala-select").value = btn.dataset.sala;
      document.getElementById("criar-data-inicio").value = btn.dataset.data;
      document.getElementById("criar-data-fim").value = btn.dataset.data;
      document.getElementById("criar-hora-inicio").value = btn.dataset.inicio;
      document.getElementById("criar-hora-fim").value = btn.dataset.fim;
      atualizarDicaCapacidadeSala();
      destacarChipHorario(btn.dataset.inicio, btn.dataset.fim);
      ativarAba("tab-criar");
    });
  });

  document.querySelectorAll(".js-cancelar-rapido").forEach((btn) => {
    btn.addEventListener("click", () => {
      executarCancelamento(Number(btn.dataset.idReserva), estado.idUsuarioAtivo);
    });
  });
}

// ============================================================
// Funcionalidade 2 — Criar Reserva (criar_reserva)
// ============================================================

function destacarChipHorario(inicio, fim) {
  document.querySelectorAll("#criar-slot-shortcuts .pill-btn").forEach((pill) => {
    pill.classList.toggle(
      "active",
      pill.dataset.start === inicio && pill.dataset.end === fim
    );
  });
}

function aplicarPresetDemonstracao(chave) {
  const selectSala = document.getElementById("criar-sala-select");
  const dataIniEl = document.getElementById("criar-data-inicio");
  const dataFimEl = document.getElementById("criar-data-fim");
  const horaIniEl = document.getElementById("criar-hora-inicio");
  const horaFimEl = document.getElementById("criar-hora-fim");
  const qtdEl = document.getElementById("criar-qtd-pessoas");

  const sala101 = estado.salas.find((s) => s.codigo_sala === "SALA-101") || estado.salas[0];
  if (sala101) {
    selectSala.value = String(sala101.id_sala);
  }

  const amanha = obterDataLocalIso(1, estado.hojeSp);
  const futuroLivre = obterDataLocalIso(12, estado.hojeSp);
  const ontem = obterDataLocalIso(-2, estado.hojeSp);

  if (chave === "valida") {
    dataIniEl.value = futuroLivre;
    dataFimEl.value = futuroLivre;
    horaIniEl.value = "10:00";
    horaFimEl.value = "12:00";
    qtdEl.value = "15";
  } else if (chave === "conflito") {
    dataIniEl.value = amanha;
    dataFimEl.value = amanha;
    horaIniEl.value = "08:00";
    horaFimEl.value = "10:00";
    qtdEl.value = "20";
  } else if (chave === "capacidade") {
    dataIniEl.value = futuroLivre;
    dataFimEl.value = futuroLivre;
    horaIniEl.value = "14:00";
    horaFimEl.value = "16:00";
    qtdEl.value = "250";
  } else if (chave === "hora_impar") {
    dataIniEl.value = futuroLivre;
    dataFimEl.value = futuroLivre;
    horaIniEl.value = "09:00";
    horaFimEl.value = "11:00";
    qtdEl.value = "15";
  } else if (chave === "fora_expediente") {
    dataIniEl.value = futuroLivre;
    dataFimEl.value = futuroLivre;
    horaIniEl.value = "06:00";
    horaFimEl.value = "08:00";
    qtdEl.value = "15";
  } else if (chave === "passado") {
    dataIniEl.value = ontem;
    dataFimEl.value = ontem;
    horaIniEl.value = "10:00";
    horaFimEl.value = "12:00";
    qtdEl.value = "15";
  } else if (chave === "outro_dia") {
    dataIniEl.value = futuroLivre;
    dataFimEl.value = obterDataLocalIso(13, estado.hojeSp);
    horaIniEl.value = "20:00";
    horaFimEl.value = "08:00";
    qtdEl.value = "15";
  }

  atualizarDicaCapacidadeSala();
  destacarChipHorario(horaIniEl.value, horaFimEl.value);
}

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

    exibirAlertaPostgres({
      tipo: "sucesso",
      titulo: resp.dados.mensagem,
      objetoBanco: resp.meta_sql.objeto_banco,
      comandoSql: resp.meta_sql.comando_sql,
    });

    // Sincroniza a aba de Agenda com a sala/data recém-reservada
    if (idSala && dataIni) {
      document.getElementById("agenda-sala-select").value = String(idSala);
      document.getElementById("agenda-data-input").value = dataIni;
      await carregarAgendaDia();
    }
    await carregarReservasUsuario();
  } catch (erro) {
    tratarErroNaTela(erro);
  }
}

// ============================================================
// Funcionalidade 3 — Cancelar Reserva (cancelar_reserva + v_reservas_usuario)
// ============================================================

async function carregarReservasUsuario() {
  if (!estado.idUsuarioAtivo) return;

  try {
    const resp = await requisitarApi(
      `/api/usuarios/${encodeURIComponent(estado.idUsuarioAtivo)}/reservas?filtro=${encodeURIComponent(
        estado.filtroReservasUsuario
      )}&limite=50`
    );
    renderizarPainelUsuario(resp.dados.reservas || [], resp.dados.resumo || {});
  } catch (erro) {
    tratarErroNaTela(erro, "Falha ao consultar v_reservas_usuario");
  }
}

function renderizarPainelUsuario(reservas, resumo) {
  const usuario = encontrarUsuario(estado.idUsuarioAtivo);
  const teto = usuario && usuario.tipo_usuario === "PROFESSOR" ? 5 : 3;
  const ativasFuturas = Number(resumo.ativas_futuras || 0);

  document.getElementById("usuario-kpi-grid").innerHTML = `
    <div class="kpi-card">
      <div class="kpi-label">Titular em Sessão</div>
      <div class="kpi-value" style="font-size:1.08rem;">${escaparHtml(usuario ? usuario.nome_usuario : "-")}</div>
      <div class="kpi-sub">${escaparHtml(usuario ? `${usuario.matricula} • ${usuario.tipo_usuario}` : "")}</div>
    </div>
    <div class="kpi-card">
      <div class="kpi-label">Reservas Ativas Futuras</div>
      <div class="kpi-value">${ativasFuturas} <span style="font-size:0.95rem;color:var(--text-muted);">/ ${teto}</span></div>
      <div class="kpi-sub">Teto validado pela trigger <code>trg_validar_regras_reserva</code></div>
    </div>
    <div class="kpi-card">
      <div class="kpi-label">Total Ativas (Histórico)</div>
      <div class="kpi-value">${Number(resumo.total_ativas || 0)}</div>
      <div class="kpi-sub">Visíveis em <code>v_reservas_usuario</code></div>
    </div>
    <div class="kpi-card">
      <div class="kpi-label">Total Canceladas</div>
      <div class="kpi-value">${Number(resumo.total_canceladas || 0)}</div>
      <div class="kpi-sub">Auditadas em <code>log_reserva</code></div>
    </div>
  `;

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
            <button
              type="button"
              class="btn ${ehAtiva ? "btn-subtle-danger" : "btn-outline"} btn-sm js-cancelar-usuario"
              data-id-reserva="${r.id_reserva}"
            >
              ${ehAtiva ? "Cancelar" : "Testar Re-cancelar"}
            </button>
          </td>
        </tr>
      `;
    })
    .join("");

  tbody.querySelectorAll(".js-cancelar-usuario").forEach((btn) => {
    btn.addEventListener("click", () => {
      executarCancelamento(Number(btn.dataset.idReserva), estado.idUsuarioAtivo);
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

    exibirAlertaPostgres({
      tipo: "sucesso",
      titulo: resp.dados.mensagem,
      objetoBanco: resp.meta_sql.objeto_banco,
      comandoSql: resp.meta_sql.comando_sql,
    });

    await carregarAgendaDia();
    await carregarReservasUsuario();
  } catch (erro) {
    tratarErroNaTela(erro);
  }
}

// ============================================================
// Funcionalidade 4 — Relatório de Ocupação Mensal (mv_ocupacao_mensal + taxa_ocupacao)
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
    tratarErroNaTela(erro, "Falha ao consultar mv_ocupacao_mensal");
  }
}

function renderizarRelatorioOcupacao(mes, linhas) {
  document.getElementById("ocupacao-mes-badge").textContent = `Competência ${mes}`;

  const totalReservas = linhas.reduce((acc, r) => acc + Number(r.total_reservas || 0), 0);
  const horasOcup = linhas.reduce((acc, r) => acc + Number(r.horas_ocupadas || 0), 0);
  const horasDisp = linhas.reduce((acc, r) => acc + Number(r.horas_disponiveis || 0), 0);
  const mediaTaxa = linhas.length
    ? linhas.reduce((acc, r) => acc + Number(r.taxa_ocupacao_pct || 0), 0) / linhas.length
    : 0;
  const ociosas = linhas.filter((r) => Number(r.total_reservas) === 0);

  document.getElementById("ocupacao-kpi-grid").innerHTML = `
    <div class="kpi-card">
      <div class="kpi-label">Reservas Ativas no Mês</div>
      <div class="kpi-value">${totalReservas.toLocaleString("pt-BR")}</div>
      <div class="kpi-sub">Agregadas em <code>mv_ocupacao_mensal</code></div>
    </div>
    <div class="kpi-card">
      <div class="kpi-label">Carga Horária Ocupada</div>
      <div class="kpi-value">${horasOcup.toFixed(0)}h <span style="font-size:0.9rem;color:var(--text-muted);">/ ${horasDisp.toFixed(0)}h</span></div>
      <div class="kpi-sub">Base institucional de 14h úteis/dia</div>
    </div>
    <div class="kpi-card">
      <div class="kpi-label">Taxa Média de Ocupação</div>
      <div class="kpi-value">${mediaTaxa.toFixed(2)}%</div>
      <div class="kpi-sub">Média entre os ${linhas.length} espaços listados</div>
    </div>
    <div class="kpi-card">
      <div class="kpi-label">Espaços Ociosos (0.00%)</div>
      <div class="kpi-value">${ociosas.length}</div>
      <div class="kpi-sub">${
        ociosas.length
          ? `Ex.: ${ociosas.map((o) => o.codigo_sala).join(", ")}`
          : "Todos os espaços tiveram uso no mês"
      }</div>
    </div>
  `;

  const tbody = document.getElementById("ocupacao-table-body");
  if (!linhas.length) {
    tbody.innerHTML = `
      <tr>
        <td colspan="8" class="empty-cell">Nenhum registro em <code>mv_ocupacao_mensal</code> para ${escaparHtml(mes)}.</td>
      </tr>
    `;
    return;
  }

  tbody.innerHTML = linhas
    .map((r, idx) => {
      const pct = Number(r.taxa_ocupacao_pct || 0);
      const largura = Math.min(100, Math.max(0, pct));
      const classeBarra = pct === 0 ? "occ-zero" : pct >= 55 ? "occ-high" : "";

      return `
        <tr class="${pct === 0 ? "row-idle" : ""}">
          <td class="mono">${idx + 1}º</td>
          <td>
            <strong>${escaparHtml(r.codigo_sala)}</strong>
            ${pct === 0 ? `<span class="badge badge-warning" style="margin-left:0.35rem;">OCIOSA</span>` : ""}
          </td>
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
          <td class="text-right">
            <button
              type="button"
              class="btn btn-outline btn-sm js-comparar-taxa"
              data-sala="${r.id_sala}"
              data-mes="${escaparHtml(r.mes)}"
              data-mv="${pct.toFixed(2)}"
            >
              Function
            </button>
          </td>
        </tr>
      `;
    })
    .join("");

  tbody.querySelectorAll(".js-comparar-taxa").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.getElementById("realtime-sala-select").value = btn.dataset.sala;
      document.getElementById("realtime-mes-input").value = btn.dataset.mes;
      consultarTaxaTempoReal(Number(btn.dataset.sala), btn.dataset.mes, Number(btn.dataset.mv));
    });
  });
}

async function consultarTaxaTempoReal(idSala, mes, valorMvOpcional = null) {
  const box = document.getElementById("realtime-result-box");
  try {
    const resp = await requisitarApi(
      `/api/ocupacao/tempo-real?id_sala=${encodeURIComponent(idSala)}&mes=${encodeURIComponent(mes)}`
    );
    const sala = encontrarSala(idSala);
    const pctLive = Number(resp.dados.taxa_ocupacao_pct);

    let comparativoHtml = "";
    if (valorMvOpcional !== null && !Number.isNaN(valorMvOpcional)) {
      const iguais = Math.abs(pctLive - valorMvOpcional) < 0.005;
      comparativoHtml = `
        <div style="margin-top:0.45rem;font-size:0.8rem;color:var(--text-secondary);">
          Retrato em <code>mv_ocupacao_mensal</code>: <strong class="mono">${valorMvOpcional.toFixed(2)}%</strong>
          ${
            iguais
              ? `• <span style="color:var(--success);font-weight:600;">Simetria exata confirmada</span>`
              : `• <span style="color:var(--warning);font-weight:600;">Diferença por reservas criadas/canceladas após último REFRESH da MV</span>`
          }
        </div>
      `;
    }

    box.innerHTML = `
      <div style="font-size:0.78rem;color:var(--text-secondary);text-transform:uppercase;font-weight:700;">
        Retorno de <code>taxa_ocupacao(${idSala}, '${escaparHtml(mes)}')</code>
      </div>
      <div style="font-size:1.55rem;font-weight:800;margin-top:0.2rem;" class="mono">
        ${pctLive.toFixed(2)}%
      </div>
      <div>Espaço: <strong>${escaparHtml(sala ? sala.codigo_sala : `#${idSala}`)}</strong> • Competência: <strong>${escaparHtml(mes)}</strong></div>
      ${comparativoHtml}
    `;
    box.classList.remove("hidden");
  } catch (erro) {
    box.classList.add("hidden");
    tratarErroNaTela(erro);
  }
}

// ============================================================
// Inicialização Geral da Aplicação
// ============================================================

async function inicializarAplicacao() {
  inicializarConsoleSql();
  inicializarAbas();

  const badgeStatus = document.getElementById("db-status-badge");
  const textoStatus = document.getElementById("db-status-text");

  try {
    const health = await requisitarApi("/api/health");
    const info = health.dados;
    estado.hojeSp = info.hoje_sp || estado.hojeSp;

    badgeStatus.className = "status-badge status-ok";
    textoStatus.textContent = `${info.role_atual} @ ${info.database_atual}`;

    const cat = await requisitarApi("/api/catalogo");
    estado.salas = cat.dados.salas || [];
    estado.usuarios = cat.dados.usuarios || [];
    estado.meses = cat.dados.meses || [];
    if (cat.dados.hoje_sp) {
      estado.hojeSp = cat.dados.hoje_sp;
    }

    // Popula seletores de salas
    popularSelectSalas(document.getElementById("agenda-sala-select"));
    popularSelectSalas(document.getElementById("criar-sala-select"));
    popularSelectSalas(document.getElementById("realtime-sala-select"));

    // Usuário inicial padrão: ALU2026001 (já possui 2 reservas futuras no seed)
    const alu1 =
      estado.usuarios.find((u) => u.matricula === "ALU2026001") || estado.usuarios[0];
    const idInicial = alu1 ? alu1.id_usuario : null;

    popularSelectUsuarios(document.getElementById("active-user-select"), idInicial);
    popularSelectUsuarios(document.getElementById("criar-usuario-select"), idInicial);
    popularSelectUsuarios(document.getElementById("cancelar-id-usuario"), idInicial);
    if (idInicial) {
      sincronizarUsuarioAtivo(idInicial);
    }

    // Datas padrão: Amanhã (D+1), onde o seed_reservas.sql criou reservas de demonstração
    const amanha = obterDataLocalIso(1, estado.hojeSp);
    document.getElementById("agenda-data-input").value = amanha;
    document.getElementById("criar-data-inicio").value = amanha;
    document.getElementById("criar-data-fim").value = amanha;
    atualizarDicaCapacidadeSala();

    // Popula meses da Materialized View (priorizando o último mês fechado p/ mostrar SALA-301 0.00%)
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
    textoStatus.textContent = "Sem conexão PostgreSQL";
    tratarErroNaTela(
      erro,
      "Não foi possível conectar ao PostgreSQL. Verifique as variáveis APP_PG* no arquivo .env e se sql/roles.sql foi aplicado."
    );
  }

  // Eventos de sincronização de usuário ativo
  document.getElementById("active-user-select").addEventListener("change", (e) => {
    sincronizarUsuarioAtivo(e.target.value);
    carregarAgendaDia();
    carregarReservasUsuario();
  });

  document.getElementById("criar-usuario-select").addEventListener("change", (e) => {
    sincronizarUsuarioAtivo(e.target.value);
  });

  // Eventos Aba 1 (Agenda)
  document.getElementById("form-filtro-agenda").addEventListener("submit", (e) => {
    e.preventDefault();
    carregarAgendaDia();
  });

  document.getElementById("agenda-sala-select").addEventListener("change", () => {
    carregarAgendaDia();
  });

  document.getElementById("agenda-data-input").addEventListener("change", () => {
    document.querySelectorAll("#agenda-date-shortcuts .pill-btn").forEach((b) =>
      b.classList.remove("active")
    );
    carregarAgendaDia();
  });

  document.querySelectorAll("#agenda-date-shortcuts .pill-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#agenda-date-shortcuts .pill-btn").forEach((b) =>
        b.classList.remove("active")
      );
      btn.classList.add("active");
      const novaData = obterDataLocalIso(Number(btn.dataset.offset), estado.hojeSp);
      document.getElementById("agenda-data-input").value = novaData;
      carregarAgendaDia();
    });
  });

  // Eventos Aba 2 (Criar Reserva)
  document.getElementById("criar-sala-select").addEventListener("change", atualizarDicaCapacidadeSala);

  document.getElementById("criar-data-inicio").addEventListener("change", (e) => {
    document.getElementById("criar-data-fim").value = e.target.value;
  });

  document.querySelectorAll("#criar-slot-shortcuts .pill-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.getElementById("criar-hora-inicio").value = btn.dataset.start;
      document.getElementById("criar-hora-fim").value = btn.dataset.end;
      destacarChipHorario(btn.dataset.start, btn.dataset.end);
    });
  });

  document.querySelectorAll(".preset-btn").forEach((btn) => {
    btn.addEventListener("click", () => aplicarPresetDemonstracao(btn.dataset.preset));
  });

  document.getElementById("form-criar-reserva").addEventListener("submit", submeterNovaReserva);

  // Eventos Aba 3 (Cancelar Reserva)
  document.querySelectorAll("#reservas-user-filter .pill-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#reservas-user-filter .pill-btn").forEach((b) =>
        b.classList.remove("active")
      );
      btn.classList.add("active");
      estado.filtroReservasUsuario = btn.dataset.filter;
      carregarReservasUsuario();
    });
  });

  document.getElementById("form-cancelar-manual").addEventListener("submit", (e) => {
    e.preventDefault();
    const idReserva = Number(document.getElementById("cancelar-id-reserva").value);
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

  document.getElementById("ocupacao-tipo-select").addEventListener("change", () => {
    carregarRelatorioOcupacao();
  });

  document.getElementById("form-taxa-realtime").addEventListener("submit", (e) => {
    e.preventDefault();
    const idSala = Number(document.getElementById("realtime-sala-select").value);
    const mes = document.getElementById("realtime-mes-input").value.trim();
    consultarTaxaTempoReal(idSala, mes);
  });
}

document.addEventListener("DOMContentLoaded", inicializarAplicacao);
