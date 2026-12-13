# Início rápido do Umbilical

Sincronize seus arquivos com o Roblox Studio, encontre a origem de erros e
rode os testes de novo pelo editor.

## Instale a CLI e o plugin

Se você usa o [Rokit](https://github.com/rojo-rbx/rokit), instale a CLI assim.

```bash
rokit add arthurffht/umbilical
```

Você também pode baixar o zip para o seu sistema na página de
[releases](https://github.com/arthurffht/umbilical/releases/latest), extrair
o arquivo e colocar o executável no `PATH`.

```bash
umbilical plugin install
```

Reinicie o Roblox Studio e abra um place local novo. O Windows 10/11 x64 foi
testado com o Studio. As versões para Windows 11 em Arm, macOS 13+ (Apple
Silicon e Intel) e Linux (x64 e arm64) são experimentais. Veja os detalhes
na [lista de plataformas](install.md#platform-support).

## Teste o projeto de exemplo

No terminal, baixe o repositório e entre na pasta do exemplo.
`locate` mostra o arquivo do módulo `Score`, e `serve` começa a sincronizar
os arquivos com o Studio.

```bash
git clone https://github.com/arthurffht/umbilical
cd umbilical/examples/first-fix
umbilical locate . --instance ReplicatedStorage.Shared.Score
umbilical serve
```

Quando o painel do Umbilical mostrar **In sync**, abra outro terminal na
pasta `examples/first-fix` e rode o teste.

```bash
umbilical test --open
```

O teste começa falhando. Siga o [passo a passo do exemplo](../../examples/first-fix/README.md)
para corrigir o módulo e rodar o teste de novo. Para parar a sincronização,
pressione Ctrl+C no terminal do servidor. Para remover a CLI e o plugin,
veja as [instruções de desinstalação](install.md#uninstall).

## Próximos passos

- [Migre um projeto do Rojo](migrate-from-rojo.md) usando o mesmo `default.project.json`.
- [Sincronize com o Studio](../guides/studio.md) ou [rode testes](../guides/testing.md) pelo terminal.
- [Conecte um agente pelo MCP](../guides/agents.md) para consultar a saída do Studio e rodar testes.
- Consulte o [índice da documentação](../README.md) para ver todos os guias e referências.
