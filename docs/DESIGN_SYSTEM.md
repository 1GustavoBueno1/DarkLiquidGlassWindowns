# Design System — Dark Liquid Glass Windows

## 1. Identidade visual

A identidade visual do projeto será denominada Dark Liquid Glass.

O design será inspirado nos seguintes conceitos:

- Liquid Glass da Apple.
- Organização funcional do Windows 11.
- Minimalismo.
- Interfaces translúcidas.
- Profundidade visual.
- Animações naturais.
- Estética monocromática.

O projeto não deverá reproduzir integralmente a identidade visual de outros sistemas operacionais.

Seu objetivo é desenvolver uma identidade própria, moderna e consistente.

## 2. Princípios de design

### 2.1. Dark-first

A interface deverá ser projetada prioritariamente para ambientes escuros.

Preto, grafite, cinza e branco constituirão a base da identidade visual.

Cores adicionais deverão possuir finalidade funcional.

Evite utilizar azul, roxo ou outras cores saturadas como elementos decorativos predominantes.

### 2.2. Minimalismo

Cada elemento visual deverá possuir uma finalidade.

Evite:

- Informações redundantes.
- Bordas excessivas.
- Sombras exageradas.
- Gradientes decorativos desnecessários.
- Ícones sem função clara.
- Elementos que aumentem a poluição visual.

### 2.3. Profundidade

A interface deverá transmitir profundidade utilizando:

- Transparência.
- Desfoque.
- Reflexos.
- Sobreposição de superfícies.
- Iluminação de bordas.
- Sombras discretas.

A profundidade deverá auxiliar na compreensão da hierarquia visual.

### 2.4. Consistência

Todos os módulos deverão compartilhar:

- Paleta de cores.
- Tipografia.
- Espaçamentos.
- Arredondamentos.
- Estados de interação.
- Linguagem de animação.
- Materiais visuais.

## 3. Paleta de cores

### Cores fundamentais

| Token | Valor inicial | Finalidade |
|---|---|---|
| background | #09090B | Fundo sólido |
| surface | #18181B | Superfícies principais |
| surface-elevated | #27272A | Superfícies elevadas |
| surface-hover | #3F3F46 | Estado de interação |
| text-primary | #F4F4F5 | Texto principal |
| text-secondary | #A1A1AA | Texto secundário |
| text-muted | #71717A | Informações complementares |
| border | #FFFFFF1A | Bordas discretas |
| highlight | #FFFFFF40 | Reflexos e destaques |

Os valores representam referências iniciais.

A aparência final das superfícies translúcidas dependerá do conteúdo presente atrás das janelas.

### Cores semânticas

| Estado | Valor inicial |
|---|---|
| Sucesso | #22C55E |
| Aviso | #EAB308 |
| Erro | #EF4444 |

Cores semânticas deverão ser utilizadas exclusivamente quando transmitirem informações relevantes.

Os ícones originais dos aplicativos deverão preservar suas respectivas identidades visuais.

## 4. Material Liquid Glass

O material Liquid Glass será constituído pela combinação de diferentes efeitos visuais.

### Camadas conceituais

1. Fundo translúcido.
2. Desfoque do conteúdo de fundo, quando disponível.
3. Tonalidade escura.
4. Reflexos especulares.
5. Iluminação discreta das bordas.
6. Sombras suaves.
7. Refração ou sua simulação, quando tecnicamente viável.

O efeito não deverá depender exclusivamente da transparência.

As superfícies devem permanecer visualmente compreensíveis mesmo quando exibidas sobre papéis de parede claros ou conteúdos complexos.

### Restrições

- Não comprometer a legibilidade.
- Não apresentar reflexos exagerados.
- Não utilizar animações contínuas desnecessárias.
- Não produzir distorções que dificultem interações.
- Não presumir que o CSS possui acesso ao conteúdo externo ao WebView.
- Não confundir desfoque com refração real.

A implementação gráfica deverá respeitar os níveis definidos em ARCHITECTURE.md e DECISIONS.md.

## 5. Design Tokens

Valores visuais compartilhados deverão ser centralizados em Design Tokens.

Os tokens poderão representar:

- Cores.
- Espaçamentos.
- Arredondamentos.
- Opacidade.
- Intensidade de desfoque.
- Sombras.
- Duração de animações.
- Tamanho de ícones.
- Tipografia.

Evite distribuir valores visuais arbitrários por diferentes componentes.

Sempre que possível, componentes deverão consumir os tokens existentes.

A implementação inicial poderá utilizar variáveis CSS integradas ao Tailwind CSS.

## 6. Tipografia

### Fonte principal

Utilizar inicialmente Segoe UI, respeitando a disponibilidade das fontes instaladas no sistema.

Fontes alternativas poderão ser avaliadas posteriormente.

### Escala tipográfica inicial

| Categoria | Tamanho |
|---|---|
| Informação auxiliar | 11 px |
| Texto pequeno | 12 px |
| Texto padrão | 14 px |
| Texto destacado | 16 px |
| Título pequeno | 18 px |
| Título principal | 22 px |

### Pesos

- Regular: 400.
- Medium: 500.
- Semibold: 600.
- Bold: 700, quando necessário.

A tipografia deverá permanecer legível em diferentes escalas de DPI.

## 7. Espaçamentos

Utilizar uma escala consistente baseada em múltiplos de 4.

| Token | Valor |
|---|---|
| space-1 | 4 px |
| space-2 | 8 px |
| space-3 | 12 px |
| space-4 | 16 px |
| space-5 | 20 px |
| space-6 | 24 px |
| space-8 | 32 px |
| space-10 | 40 px |
| space-12 | 48 px |

Valores excepcionais poderão ser utilizados quando necessários para alinhamento óptico ou integração com o sistema operacional.

## 8. Arredondamentos

| Token | Valor inicial |
|---|---|
| radius-sm | 6 px |
| radius-md | 10 px |
| radius-lg | 14 px |
| radius-xl | 18 px |
| radius-2xl | 24 px |
| radius-full | Circular |

Superfícies principais poderão utilizar arredondamentos maiores.

Elementos internos deverão possuir arredondamentos proporcionais à superfície que os contém.

O arredondamento da barra de tarefas poderá ser configurável futuramente.

## 9. Iconografia

Os ícones de ações deverão utilizar uma linguagem visual consistente.

Características:

- Traços simples.
- Espessura consistente.
- Boa legibilidade.
- Alinhamento óptico.
- Ausência de detalhes desnecessários.

### Tamanhos iniciais

| Categoria | Tamanho |
|---|---|
| Ícone pequeno | 16 px |
| Ícone padrão | 20 px |
| Ícone destacado | 24 px |
| Ícone de aplicativo | 32 px |
| Ícone de aplicativo ampliado | 40 px |

Ícones de aplicativos deverão ser obtidos preferencialmente por mecanismos nativos do Windows.

Não substituir automaticamente os ícones originais dos aplicativos.

Uma biblioteca de ícones poderá ser introduzida quando houver necessidade concreta.

## 10. Animações e movimento

As animações deverão transmitir fluidez, continuidade e naturalidade.

Devem auxiliar na compreensão das mudanças de estado.

### Durações iniciais

| Categoria | Duração |
|---|---|
| Resposta imediata | 80–120 ms |
| Hover | 120–160 ms |
| Transição padrão | 160–220 ms |
| Abertura de painel | 180–260 ms |
| Transição complexa | 250–350 ms |

Os valores poderão ser ajustados conforme testes de experiência e desempenho.

### Propriedades preferenciais

Priorizar animações utilizando:

- Transform.
- Opacity.

Animações de propriedades que provoquem recálculo de layout ou repinturas frequentes deverão ser avaliadas individualmente.

### Comportamento

- Responder rapidamente às interações.
- Evitar atrasos artificiais.
- Permitir interrupção de animações por novas interações.
- Evitar movimentos exagerados.
- Respeitar as preferências de redução de movimento do usuário.

Bibliotecas de animação somente serão adicionadas quando tecnicamente justificadas.

## 11. Estados de interação

Componentes interativos deverão considerar:

### Default

Estado padrão do componente.

### Hover

Destaque visual discreto ao posicionar o cursor.

### Pressed

Resposta visual ao pressionar um elemento.

### Active

Indicação de que uma funcionalidade está ativa.

### Focus

Indicação perceptível de foco por teclado.

### Disabled

Indicação clara de indisponibilidade.

### Loading

Indicação de operação em andamento, quando necessário.

Nenhum estado deverá depender exclusivamente de uma mudança de cor difícil de perceber.

## 12. Barra de tarefas

A barra de tarefas constitui a primeira funcionalidade visual do projeto.

### Características principais

- Posicionamento inferior.
- Aparência flutuante.
- Organização centralizada.
- Material Dark Liquid Glass.
- Bordas arredondadas.
- Indicadores de aplicativos ativos.
- Animações discretas.
- Espaçamento consistente.
- Integração visual com o desktop.

### Estrutura conceitual

A barra poderá ser organizada em três grupos:

**Navegação**

- Botão Iniciar.
- Atalhos de navegação, quando necessários.

**Aplicativos**

- Aplicativos fixados.
- Aplicativos em execução.
- Indicadores de atividade.

**Sistema**

- Relógio.
- Indicadores disponíveis.
- Acesso à central de controle.

A organização definitiva deverá ser validada por protótipos.

### Dimensões iniciais propostas

| Propriedade | Valor |
|---|---|
| Altura | 56 px |
| Tamanho dos ícones | 32 px |
| Área interativa | 44 × 44 px |
| Distância da borda inferior | 12 px |
| Arredondamento | 16 px |
| Espaçamento entre itens | 4–8 px |

Esses valores são referências iniciais em pixels lógicos.

A implementação deverá considerar DPI, resolução e área útil do monitor.

### Indicadores de atividade

Aplicativos em execução deverão possuir um indicador discreto.

A janela atualmente ativa poderá possuir um destaque adicional.

Evite depender exclusivamente de mudanças de cor.

### Comportamento visual

- Resposta suave ao posicionamento do cursor.
- Feedback imediato ao clicar.
- Animações de entrada e saída de aplicativos.
- Ausência de animações decorativas contínuas.
- Comportamento adequado em aplicações de tela cheia.

## 13. Menu Iniciar

O Menu Iniciar deverá compartilhar a identidade visual da barra de tarefas.

### Características

- Painel flutuante.
- Material Dark Liquid Glass.
- Pesquisa integrada.
- Aplicativos fixados.
- Catálogo de aplicativos.
- Atalhos importantes.
- Opções de energia.
- Navegação por teclado.

Sua abertura deverá transmitir continuidade visual em relação à barra de tarefas.

Evite reproduzir integralmente o layout do Windows 11.

A estrutura definitiva será estabelecida durante o desenvolvimento do módulo.

## 14. Central de controle

A central de controle deverá disponibilizar acesso rápido aos principais recursos do sistema.

### Componentes previstos

- Wi-Fi.
- Bluetooth.
- Volume.
- Brilho.
- Dispositivos de áudio.
- Controles de mídia.

### Linguagem visual

- Botões translúcidos.
- Superfícies agrupadas.
- Controles deslizantes.
- Estados ativos facilmente identificáveis.
- Informações objetivas.
- Painéis expansíveis quando necessários.

A interface não deverá oferecer operações que o backend ainda não consiga executar.

Estados ativos deverão representar informações reais provenientes do Rust.

## 15. Componentes reutilizáveis

Os componentes compartilhados poderão incluir:

- GlassSurface.
- GlassPanel.
- GlassButton.
- IconButton.
- AppIcon.
- ActivityIndicator.
- Toggle.
- Slider.
- Tooltip.
- SearchInput.
- Divider.
- ContextMenu.

A lista representa componentes previstos.

Não deverão ser implementados antecipadamente sem utilização concreta.

O componente responsável pelo material visual de vidro deverá permitir evolução e substituição de sua implementação sem exigir a reescrita de todos os módulos.

## 16. Modos de qualidade gráfica

A aplicação poderá oferecer três modos gráficos.

### Performance

Priorizar baixo consumo de recursos.

- Superfícies sólidas ou transparência simples.
- Reflexos reduzidos.
- Animações simplificadas.
- Ausência de efeitos complexos de refração.

### Equilibrado

Priorizar equilíbrio entre aparência e desempenho.

- Transparência.
- Desfoque nativo, quando disponível.
- Reflexos.
- Animações suaves.
- Efeitos moderados de vidro.

### Liquid Glass

Priorizar fidelidade visual.

- Efeitos avançados.
- Reflexos aprimorados.
- Simulação de refração.
- Refração real, somente se tecnicamente validada.

Nenhum modo deverá comprometer a estabilidade do sistema.

A existência de um modo gráfico avançado não elimina a necessidade de otimização.

## 17. Fallbacks visuais

O sistema deverá possuir alternativas visuais quando determinados efeitos estiverem indisponíveis.

Situações previstas:

- Falha na composição gráfica.
- API incompatível.
- Desempenho insuficiente.
- Transparência desativada no Windows.
- Economia de energia.
- Alto contraste.
- Preferência por redução de movimento.

O fallback deverá preservar a identidade visual, a legibilidade e todas as funcionalidades.

## 18. Acessibilidade

A interface deverá considerar:

- Navegação por teclado.
- Indicadores visíveis de foco.
- Contraste adequado.
- Áreas interativas suficientemente grandes.
- Informações acessíveis sem depender exclusivamente de cores.
- Preferência por redução de movimento.
- Diferentes escalas de DPI.
- Legibilidade sobre fundos variados.

A estética nunca deverá comprometer a usabilidade.

## 19. Desempenho visual

A interface deverá permanecer eficiente quando estiver ociosa.

Requisitos:

- Evitar animações infinitas.
- Evitar atualizações sem mudanças visuais.
- Evitar polling destinado exclusivamente à apresentação.
- Evitar repinturas frequentes e desnecessárias.
- Evitar efeitos gráficos de alto custo sem justificativa.
- Evitar renderizações excessivas.
- Medir o impacto de efeitos de composição gráfica.

O relógio da barra deverá atualizar somente quando houver necessidade de alterar a informação exibida.

## 20. Orientações para os agentes

O Codex será o responsável principal pela implementação do Design System e dos componentes visuais.

O Claude Code será responsável pelas integrações gráficas que dependam de Rust ou das APIs nativas do Windows.

O Antigravity poderá auxiliar na experimentação visual e nos testes de componentes web.

O ChatGPT será responsável pela consolidação das decisões visuais e arquiteturais junto ao desenvolvedor.

Os agentes não deverão:

- Alterar a identidade visual sem autorização.
- Introduzir cores decorativas fora da paleta.
- Modificar regras do backend para atender exclusivamente a necessidades estéticas.
- Adicionar bibliotecas visuais sem justificativa.
- Priorizar aparência em detrimento de desempenho ou acessibilidade.
- Declarar efeitos nativos como funcionais sem testes no desktop real.

## 21. Validação visual

Novos componentes deverão ser avaliados considerando:

- Consistência visual.
- Fidelidade à identidade Dark Liquid Glass.
- Legibilidade.
- Contraste.
- Fluidez.
- Responsividade.
- Escalas de DPI.
- Comportamento sobre fundos claros e escuros.
- Consumo de recursos.
- Acessibilidade.

Protótipos executados no navegador não substituem testes de composição gráfica no Windows.

## 22. Evolução do Design System

O Design System deverá evoluir conforme os resultados das provas de conceito e as necessidades reais do projeto.

Valores de cores, dimensões, animações e espaçamentos poderão ser ajustados mediante aprovação.

Mudanças deverão preservar a consistência entre os módulos existentes.

O objetivo final é desenvolver uma interface moderna, elegante, funcional e reconhecível, sem comprometer o desempenho e a estabilidade do Windows.