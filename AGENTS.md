# Orientações dos agentes — Dark Liquid Glass Windows

## 1. Visão geral do projeto

O projeto tem como objetivo modernizar a experiência visual e funcional do Windows, tendo o Windows 10 como plataforma prioritária, com uma interface inspirada na organização do Windows 11 e na identidade visual Liquid Glass da Apple.

O projeto deve priorizar:

- Desempenho.
- Estabilidade.
- Segurança.
- Manutenibilidade.
- Reversibilidade.
- Consistência visual.
- Baixo consumo de recursos.

A aplicação não deve modificar arquivos internos do Windows ou comprometer a integridade do sistema operacional.

## 2. Stack tecnológica

### Backend

- Rust.
- Tauri 2.
- windows-rs.
- APIs nativas do Windows.

### Frontend

- React.
- TypeScript.
- Vite.
- Tailwind CSS.

### Ferramentas auxiliares

- Git para versionamento.
- JSON para persistência inicial das configurações.

Dependências adicionais devem ser introduzidas somente quando houver justificativa técnica.

## 3. Arquitetura

O projeto utiliza um monólito modular como estrutura principal, combinado com:

- Organização por funcionalidades (Vertical Slice Architecture).
- Separação de responsabilidades.
- Princípios da arquitetura hexagonal, quando necessários.
- Princípios da Clean Architecture.
- Comunicação orientada a eventos (Event-Driven).
- Gerenciamento de estado baseado em um modelo simplificado de atores (Actor Model).
- Processo guardião independente para recuperação após falhas (Guardian).

O backend Rust é a fonte única da verdade para o estado compartilhado da aplicação.

O React é responsável pela renderização, interações visuais e estados locais de apresentação.

As integrações nativas com o Windows devem permanecer isoladas da lógica pura da aplicação.

Evite abstrações prematuras e complexidade arquitetural desnecessária.

## 4. Responsabilidades dos agentes

### ChatGPT — Arquitetura e orientação técnica

- Planejamento do projeto.
- Definição da arquitetura.
- Pesquisa técnica.
- Definição de requisitos.
- Elaboração de tarefas para os agentes.
- Documentação.
- Revisão de código.
- Explicação de conceitos técnicos.

### Claude Chat — Consultoria técnica

- Revisão independente da arquitetura.
- Análise crítica de decisões técnicas.
- Identificação de riscos.
- Avaliação de alternativas arquiteturais.

### Claude Code — Backend e engenharia de sistemas

- Desenvolvimento em Rust.
- Integração nativa com Tauri.
- Integração com as APIs do Windows.
- Concorrência e gerenciamento de threads.
- Gerenciamento de estado.
- Gerenciamento de janelas e processos.
- Mecanismos de recuperação.
- Segurança e desempenho do backend.

### Codex — Frontend e qualidade de software

- Desenvolvimento em React e TypeScript.
- Implementação do Design System.
- Desenvolvimento dos efeitos visuais Liquid Glass.
- Animações e interações.
- Desempenho do frontend.
- Testes automatizados.
- Revisão independente do backend.

### Antigravity / Gemini — Suporte auxiliar

- Prototipagem.
- Experimentação visual.
- Testes de interface no navegador.
- Pequenas alterações visuais.
- Tarefas auxiliares de baixa complexidade.

Os agentes somente devem atuar fora de suas responsabilidades principais quando explicitamente solicitado.

## 5. Fluxo obrigatório de desenvolvimento

Antes de implementar qualquer tarefa:

1. Leia o arquivo AGENTS.md.
2. Consulte a documentação relevante.
3. Analise o código existente.
4. Compreenda o objetivo e o escopo da tarefa.
5. Identifique riscos e impactos arquiteturais.
6. Implemente somente a funcionalidade solicitada.
7. Execute os testes e validações relevantes.
8. Apresente os resultados e as limitações encontradas.

Não presuma requisitos que não estejam documentados.

## 6. Limitações de escopo

Os agentes não devem:

- Modificar funcionalidades não relacionadas à tarefa.
- Realizar refatorações desnecessárias.
- Alterar a arquitetura sem autorização.
- Adicionar dependências desnecessárias.
- Modificar configurações não relacionadas à tarefa.
- Remover funcionalidades existentes sem autorização.
- Gerar código estrutural desnecessário.
- Implementar antecipadamente funcionalidades futuras.
- Realizar commits sem autorização explícita.
- Sobrescrever o trabalho de outros agentes.
- Excluir ou reverter alterações realizadas pelo desenvolvedor.

Caso uma tarefa exija modificações fora do escopo original, explique a necessidade antes de prosseguir.

## 7. Gerenciamento de dependências

Antes de adicionar uma dependência, avalie:

- Necessidade técnica.
- Estado de manutenção.
- Implicações de segurança.
- Compatibilidade com Windows 10.
- Licenciamento.
- Impacto no desempenho.
- Alternativas nativas disponíveis.

Não adicione uma biblioteca apenas para evitar a implementação de uma pequena quantidade de código simples.

Dependências de grande impacto exigem aprovação explícita.

## 8. Diretrizes de Rust

- Priorize código Rust seguro.
- Isole código unsafe nos adaptadores de plataforma.
- Documente as garantias de segurança dos blocos unsafe.
- Evite clonagens e alocações desnecessárias.
- Trate erros explicitamente.
- Evite unwrap e expect em fluxos de produção com erros recuperáveis.
- Nunca bloqueie a thread principal da interface.
- Respeite os requisitos de threads das APIs do Windows.
- Gerencie corretamente handles e recursos nativos.
- Utilize timeouts em operações potencialmente bloqueantes.
- Isole detalhes específicos da plataforma.

Não introduza traits, interfaces ou camadas de abstração sem justificativa concreta.

## 9. Diretrizes de frontend

- Utilize TypeScript com tipagem estrita.
- Evite o uso desnecessário de any.
- Mantenha componentes focados e reutilizáveis.
- Preserve o estado compartilhado oficial no Rust.
- Utilize estados locais do React para apresentação e interações.
- Respeite o Design System Dark Liquid Glass.
- Evite renderizações desnecessárias.
- Evite animações decorativas contínuas.
- Priorize animações eficientes para a GPU.
- Preserve a acessibilidade por teclado.
- Garanta legibilidade e contraste adequados.

O frontend não deve executar diretamente operações privilegiadas do sistema operacional.

## 10. Comunicação IPC

A comunicação entre React e Rust deve utilizar comandos e eventos explicitamente definidos pelo Tauri.

- Valide os dados recebidos pelos comandos.
- Mantenha contratos IPC tipados.
- Exponha somente os comandos necessários.
- Utilize permissões mínimas para cada janela.
- Não exponha execução arbitrária de comandos do sistema.
- Resolva identificadores e destinos de aplicativos no Rust.
- Evite transferências desnecessárias de grandes volumes de dados.

Nunca considere um dado confiável apenas por ter sido enviado pelo frontend.

## 11. Integração com Windows

- Priorize APIs documentadas pela Microsoft.
- Isole APIs não documentadas em adaptadores específicos.
- Registre exceções em docs/DECISIONS.md.
- Forneça alternativas de funcionamento (fallbacks), quando possível.
- Não modifique arquivos internos do Windows.
- Não exija privilégios administrativos por padrão.
- Respeite aplicações e jogos em tela cheia.
- Considere múltiplos monitores e alterações de DPI.
- Trate reinicializações do Windows Explorer quando necessário.

A barra de tarefas original deve permanecer disponível durante as etapas iniciais do desenvolvimento.

Nenhuma funcionalidade poderá ocultar ou modificar a barra original até que o mecanismo de recuperação tenha sido implementado, testado e aprovado.

## 12. Desempenho

O desempenho é um requisito fundamental do projeto.

Os agentes devem:

- Evitar polling desnecessário.
- Priorizar eventos nativos quando forem confiáveis.
- Evitar loops de espera ocupada (busy loops).
- Evitar tráfego IPC excessivo.
- Não bloquear callbacks de eventos.
- Minimizar o consumo de CPU e GPU em repouso.
- Considerar o consumo de memória de cada WebView.
- Realizar medições antes de introduzir otimizações complexas.

Afirmações sobre desempenho devem ser sustentadas por medições, e não apenas por suposições.

## 13. Segurança

- Respeite o princípio do menor privilégio.
- Valide todas as entradas externas.
- Não exponha informações confidenciais.
- Não execute comandos não confiáveis.
- Evite carregar conteúdo remoto em WebViews privilegiadas.
- Utilize políticas restritivas de segurança de conteúdo (CSP).
- Trate títulos de janelas e dados de aplicativos externos como entradas não confiáveis.
- Nunca desative mecanismos de segurança apenas para solucionar um problema de desenvolvimento.

## 14. Testes e validação

Novas funcionalidades devem possuir validações adequadas.

Dependendo da tarefa, elas poderão incluir:

- Testes unitários.
- Testes de integração.
- Verificação de compilação.
- Verificação de tipos TypeScript.
- Linting.
- Testes manuais no desktop.
- Medições de desempenho.

Não afirme que um teste foi aprovado sem que ele tenha sido realmente executado.

Informe quais testes não puderam ser realizados e os respectivos motivos.

## 15. Documentação

Atualize a documentação quando uma implementação aprovada modificar:

- A arquitetura.
- Contratos públicos.
- A utilização de APIs nativas.
- Dependências.
- Premissas de segurança.
- Limitações conhecidas.

Decisões arquiteturais relevantes devem ser registradas em docs/DECISIONS.md.

## 16. Filosofia de desenvolvimento

Evite overengineering.

Priorize a implementação mais simples que satisfaça os requisitos atuais, preservando os limites arquiteturais.

Não implemente funcionalidades apenas porque elas poderão ser úteis futuramente.

O desenvolvedor responsável também utiliza este projeto como uma oportunidade de aprendizado em engenharia de software.

Decisões técnicas importantes devem ser explicadas, especialmente aquelas relacionadas a:

- Rust.
- Ownership e Borrowing.
- Gerenciamento de memória.
- Concorrência.
- Threads.
- Integração com Windows.
- Segurança.
- Arquitetura de software.
- Escolhas técnicas e suas consequências.

O objetivo não é apenas entregar código funcional, mas permitir que o desenvolvedor compreenda seu funcionamento.

As explicações e os relatórios dos agentes devem ser apresentados em português brasileiro.

## 17. Relatório de conclusão

Ao finalizar cada tarefa, apresente:

- Resumo da implementação.
- Arquivos criados ou modificados.
- Decisões técnicas e justificativas.
- Dependências adicionadas, caso existam.
- Testes executados e seus resultados.
- Limitações conhecidas.
- Possíveis riscos e problemas.
- Sugestão para a próxima etapa.

Nunca oculte falhas, implementações incompletas ou suposições.

A aprovação final pertence ao desenvolvedor responsável pelo projeto.