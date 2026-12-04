# Dados brutos — PoC 2.1.2, execução de 2026-12-02 (instrumento v1)

Cópia fiel, sem alterações, dos arquivos gerados pela execução completa de
2026-12-02 (22:53–00:13), originalmente gravados em uma pasta temporária fora
do repositório. `SHA256SUMS` contém os hashes conferidos na cópia (2026-12-04).

Estes dados foram coletados com a **primeira versão** dos scripts
(`measure.ps1`/`run-baseline.ps1` do commit `5f1a51d`). Limitações conhecidas,
corrigidas na versão atual dos scripts:

- O status de cada valor do PDH não era verificado; uma leitura ausente podia
  virar 0. Nos 300 × 6 registros com app, memória e número de processos nunca
  chegaram a zero, mas zeros de CPU e GPU não podem ser diferenciados de
  leituras ausentes.
- `*.summary.csv`: a "mediana" é o elemento central inferior (n = 300 é par),
  e não a média dos dois centrais.
- As colunas `priv_*` estão em **MiB** (bytes / 1.048.576), embora rotuladas
  "MB" na documentação original.
- Os números usam vírgula decimal (cultura pt-BR). `run.log` está em UTF-16.
- Não há coluna de total de memória por amostra; as tabelas corrigidas em
  `docs/poc/2.1.2-transparencia.md` somam `priv_app + priv_webview` em cada
  amostra antes de calcular as estatísticas.

Não sobrescreva nem edite estes arquivos. Novas execuções geram diretórios
próprios (`run-<data>-<id>`).
