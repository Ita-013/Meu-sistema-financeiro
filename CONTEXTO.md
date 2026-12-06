# Meu Caixa — contexto técnico
Regras fixas: MEMORIA.md. Procedimento: CLAUDE.md. O que subiu e quando: `git log` (aqui não se registra status de publicação).

## O que é
Sistema de finanças pessoais em página web, arquivo único `index.html`. Uso pessoal; o controle vinha de planilha anual (importado jan–out/2026).
- Código: GitHub `Ita-013/Meu-sistema-financeiro`, branch `main`. Deploy: Vercel (https://meu-sistema-pink.vercel.app), publica sozinho ao atualizar a main.
- Dados: Firebase (login por e-mail + Firestore, documento `users/{uid}` com campo `data` em JSON). Banco: Pluggy (Open Finance).
- Push diário às 9h (Brasília): cron `/api/daily` (`0 12 * * *` UTC) atualiza o Pluggy, calcula atrasadas, vence hoje e movimentações novas e envia FCM, com o app fechado. O app não repete o aviso no mesmo dia.

## Mapa (nomes de função; ache com `grep -n "function nome" index.html`)
- Base: `S`, `persist`, `norm`, `toast`, `askDel`, `fillCats`, `MONEY`/`num` (máscara de valor).
- Resumo: `render` (cálculo do Sobrou em `bal`), `detail`, `renderFat`/`detailFat`, `renderOced`/`ocApply` (card Despesas), `renderIced`/`icApply` (card Receitas).
- Lançamentos: `openEt`/`etDel`, `parUI`/`parPrev`; ordenação `lsort` (declarada no topo).
- Compromissos: `occ`/`fatOcc`, `renderComp`, `openForm`, `recvOf`.
- Orçamentos: `renderSheet`, `setPlan`/`setCell`, `bAt`, `renameCat`, `dstart`/`dmove`/`dend`; itens da célula Plan: `S.pitems`, pop-up `#pim` (`piOpen`/`piSave`/`piView`/`piPar`/`piSetOwn`/`piMark`/`piDrop`); lançamentos do Real: pop-up `#rrm` (`rrOpen`/`rrTx`, célula `td[data-rr]`); pop-up do Real da caixinha: `cxrOpen`/`cxrShow` (`#cxrm`; `#cxr` já é do Resumo).
- Caixinhas: `cxMove`, `renderCx`, `cxOced`, `openCxNew`.
- Conciliação/Pluggy: `renderRec`, `recImport`, `cpCands`/`cpSug`, `inst*`, `pgIngest`, `pgSkip`, `pgSync`, `pgAuto`, `pgShow`, `recUndoTx`.
- Importar/exportar: `importText`, `parseCSV`/`parseOFX`. Nuvem/acesso: `startCloud`, `applyCloud`, `reinit`, `lockNow`, `wipeAll`. Tema: `setTema`/`applyTheme`.
- Notificações: bloco "notificações do navegador" (`nf*`), `pushRegister`. Convite: `inviteInit`/`doInvite`.
- Servidor: `api/pluggy.js` (consulta, refresh e cadastro do webhook, action `hook`), `api/daily.js` (cron), `api/hook.js` (webhook do Pluggy → push na hora), `lib/hook.js` (assinatura), `api/push.js`, `api/invite.js`; `lib/google.js` (Firestore, FCM, Auth), `lib/store.js` (escolhe Firebase ou Supabase pelo id: UUID = Supabase; `whoami` pelo emissor do token) e `lib/supabase.js` (REST com a chave de serviço: `loadState` via `load_all_for`, `push_state`), `lib/plan.js` (atrasadas/vencimentos, espelha o app), `lib/bank.js` (refresh do Pluggy e contagem). `sw.js` (service worker + push).
- Supabase (backend padrão): `USE_SB` (let; verdadeiro salvo `?backend=firebase`, gravado em `caixa-backend`), `sendSB`/`pullSB`/`applyCloudSB`, `sbSnap` (`caixa-sbsnap`, apagado ao sair), `S.sbh`; `Mapa` = cópia de `lib/mapa.js` (rode `node tools/embutir-mapa.js` ao mexer nele).
- Ferramentas: `tools/servidor-testes.js` (fetch simulado), `tools/003-server.sql`, `tools/sync-memoria.sh`, `tools/verificar.sh`, `tools/checar-cores.sh`, `tools/teste-chrome.js`, `tools/regressao.js` + `regressao-estado.json` (contagem e aposentadoria por teste; roteiro: TESTES.md). Backup: `bkData`; parcela excluída: `parDrop`; ajuda: botões `.inf`.

## Armadilhas
- Cartão: `date` é o vencimento da fatura (define o mês do lançamento) e `pd` a data da compra. Lançamentos mostra e ordena por `pd||date`; o filtro do mês usa `date`. Fatura em aberto entra em A pagar, não em Despesas.
- Caixinha: `cxMove` cria lançamento `out` com categoria `Caixinhas` (retirada = `in`). Eles entram em `inc`/`exp` e no Sobrou; o Resumo só os esconde de Receitas/Despesas na exibição e os mostra no quadro Caixinhas. Orçado x realizado depende de `inc`/`exp`: não mudar essas variáveis.
- Ordem de carregamento: estado usado por `render` (`recF`, `lsort`…) fica no TOPO do script; `occ()`/`cdt` só rodam com `window.compReady` (senão: "Cannot access 'cdt' before initialization").
- Conciliação: origem pelo tipo da conta (`kind`: BANK x CREDIT). "Lançar sugeridas" não inclui as com compromisso sugerido (confirmação individual). "Desfazer lançamento" só em conciliada que o app lançou (sem `lk`). `pgSkip` ignora sozinho rendimento, cofrinho, pagamento de fatura e transferências suas.
- Pluggy: o app só LÊ; item parado = movimentações ausentes. O refresh (`PATCH /items/{id}`, `refresh` em `lib/bank.js`) roda no push das 9h (espera até 35 s) e no botão ⟳ (`pgSync(true,true)`, até 28 s; 3 por 10 min). `vercel.json` dá 60 s às funções. Gasta cota do plano (botão + cron = 2 no dia). `LOGIN_ERROR`/`OUTDATED`/`WAITING_USER_*` vira aviso "Um banco pede atenção".
- Push: `FIREBASE_SERVICE_ACCOUNT` inválida/incompleta dá 500 "config" e nenhum aparelho é cadastrado: conferir primeiro e fazer Redeploy. Último envio em `push/{uid}` (`lastRun`/`lastResult`), mostrado na aba ⚙ ("Servidor"). Uma conta por aparelho (`pushUid`, `cfg.onUid`). Horário fixo, sem seletor.
- Webhook: o app (`pgHook`, `S.pgHook.v`=`HOOK_V`) cadastra no Pluggy da conta `item/updated` e `transactions/created` para `/api/hook?u={uid}` com cabeçalho `X-Caixa-Sig` (HMAC do uid com `CRON_SECRET`). O hook não faz refresh, conta as novas fora de `push/{uid}.seen` (ids já avisados, até 400; o cron também grava) e envia FCM; `transactions/created` espera 20 s para não duplicar. Resultado em `lastHook`/`lastHookResult`, na linha "Servidor" da ⚙. Não confirmado se itens MeuPluggy disparam o webhook no auto-sync.
- Conciliação: lista, contadores, Lançar sugeridas e Restaurar ignoradas valem só para o mês do topo (`x.date`); o número na aba ⚙ conta todos; `#rc-out` leva ao mês com pendência.
- Supabase: projeto novo não dá permissão de tabela ao papel `authenticated` sozinho; sem o `grant` do `002-sync.sql` o `load_all` responde 403 ("permission denied for table").
- Vercel Hobby: cron só 1x/dia, precisão ±1 h, log ~1 h, até 100 crons por projeto.
- Convite: `ADMIN_UID` na Vercel aceita vários uids separados por vírgula (Firebase e Supabase). No Supabase o convite usa `/auth/v1/invite` (e `/recover` se o e-mail já existe), com destino fixo `APP_URL` em `api/invite.js`; exige em Authentication > URL Configuration o endereço do app em Redirect URLs; o e-mail padrão do Supabase tem limite baixo por hora. Link do e-mail abre a tela `#pw` (`sbLinkInfo`, `pwErr`, `doSetPw`, `SBLINK`; R106). No Firebase: fora do código, UID em Firebase > Authentication > Usuários e desligar "Enable create (sign-up)" no Firebase. Se `create` der PERMISSION_DENIED, a conta de serviço precisa do papel "Firebase Authentication Admin".
- Itens do Plan: o valor continua em `S.sheet` (soma dos itens = parte própria; parcelas nas linhas `p`); `S.pitems` só guarda quando há mais de um item ou descrição. Plan mudado fora do pop-up (Resumo, "Transformar real em planejado") não mexe nos itens: `piView` mostra a diferença como item "Ajuste feito fora da planilha". A célula é `<input readonly>` (abre o pop-up no foco) para não quebrar os testes que digitam nela.
- Planilha: Real dos gastos com Plan ganha pílula (`s-ok` < 70%, `s-warn` 70–100%, `s-over` acima; vars `--pk-*` por tema); linhas alternadas `.zb` (`RZ` zera em cada grupo). Ajuste no Real da caixinha cria `cxMove` com `note` "Ajuste de planilha".
- Barras das despesas: verde < 70%, laranja de 70% a 100% (cheia e sem tracejado em 100%), vermelho escuro acima ("estourou"), cinza sem orçamento. Receitas e caixinhas ficam cheias ao atingir. O laranja tem a largura real (`flex-basis` = %, mín. 70 px); a partir de 85% o tracejado fica vazio (`.bd.t`) e o saldo vai abaixo da barra (`.bres`, verde), porque o número não cabe.
- Variáveis da Vercel: `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` (só servidor), `FIREBASE_SERVICE_ACCOUNT`, `CRON_SECRET`, `FIREBASE_API_KEY`, `PLUGGY_ENC_KEY`, `ADMIN_UID`. Notificações precisam ser ativadas no app (aba ⚙) em cada aparelho.

## Histórico
- 11 a 14/11/2026: push diário às 9h e ⟳ do Pluggy; títulos acima dos campos; conciliação com compromisso sugerido e desfazer; caixinhas redesenhadas; dados isolados por conta; máscara de valor; cadastro só por convite; planilha de Orçamentos (pílulas, pop-up do Real); webhook do Pluggy; desbloqueio por WebAuthn; testes com contagem e aposentadoria (`regressao-estado.json`).
- 16 a 17/11/2026: linha de total na planilha (`gsTotals`); barra do orçado x realizado mostra o uso real perto do limite (R100, R104).
- 20/11/2026: migração Firestore → Supabase: schema/RLS (`tools/schema.sql`), conversão S⇄linhas (`lib/mapa.js`, embutido por `tools/embutir-mapa.js`), funções SQL (`002-sync.sql`, `003-server.sql`), camada Supabase no app (`USE_SB`, `sendSB`/`pullSB`; R105), servidor em modo duplo (`lib/store.js`), tela de criar senha e convite (`#pw`; R106); Supabase é o backend padrão. Contas migradas por `tools/migrar-sql.js` (JSON do Firebase → SQL): a principal e victoriagrangense@gmail.com; as outras 2 contas não serão migradas.
- 20/11/2026: removido o `pluggy.js` antigo da raiz e sua tag `<script>` (sumiu o erro "module is not defined").
- 29/11/2026: menu só com ícones (SVG inline, nome em `aria-label`/`title`); pendências da conciliação viram selo `.nb` na ⚙.
- 06/12/2026: Plan da planilha por itens (valor + descrição) num pop-up ao tocar na célula; mês vazio copia os itens até dezembro, editar muda só o mês; canto `--am` nas células com detalhe; "Orçado em detalhe" no Resumo; tocar no Real abre os lançamentos do mês que formam a célula (`rrTx` usa o mesmo filtro do `RC`), com edição e atalho para o Plan; acompanha renomear/excluir, backup e Supabase (`user_settings.extra`, sem mudar o schema); R107, R108.

## Pendências
- Migração Firestore → Supabase: dados e login já no Supabase (`?backend=firebase` é a saída de emergência). Falta tirar o Firestore do app (Firebase fica só no FCM) e manter o Firestore como backup por semanas. Conta migrada precisa reconectar o Pluggy (segredo selado com o uid antigo) e reativar notificações. Decisões: PK `(user_id, id)` com os ids numéricos do app; campos não mapeados em `extra jsonb`; `push_state` sem policy (só `service_role`, que fica só na Vercel); `S` em memória, sincroniza por diferença.
- Pluggy: itens "MeuPluggy" (proxy) não aceitam `PATCH /items`; atualizam 1x/dia no horário da conexão original, então o refresh do cron e do ⟳ não força nada (`refresh` em `lib/bank.js` só acompanha o status). Se a leitura vier velha, o limite é do Pluggy, não do app.
- Conferir na linha "Servidor" da ⚙ se o "Aviso do banco na hora" chega quando o MeuPluggy atualiza (se nunca chegar, o proxy não dispara webhook).
- Segurança: conferir as regras do Firestore (só `users/{uid}` com o próprio uid; `push/*` só pelo servidor) e apagar contas desconhecidas. Opcional: restringir a API key por referrer e exigir senha mais forte.
- Aguardando aprovação (visual): `confirm()` nativos, "Remover" banco e "Esquecer" regra fora do padrão; busca em Lançamentos. Decidido: Conciliação fica dentro da ⚙, não separar.
- Estresse (TESTES.md parte 3): conciliação lenta acima de ~2.000 pendências; estado corrompido derruba a abertura (falta normalizar na carga); cabeçalhos de segurança no `vercel.json` (CSP, X-Frame-Options, nosniff).
- Decidir se o backup deve levar as pendências da conciliação (`rec`).
- Trocar `#052E16` fixo em `.oks` e `.svd` por `var(--on-in)` (o `verificar.sh` avisa; muda o tema rosa: pedir aprovação).
- Apagar no GitHub as branches antigas já mescladas (claude/push-diario, claude/titulos-compromisso, claude/corrige-carregamento).
- Transformar em app instalável (APK Android).
- Ideia, se mais gente usar: horário do push por usuário (`/api/daily?h=HH`).
