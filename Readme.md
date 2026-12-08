# Modelagem de Dados e Normalização (3FN)

Este documento apresenta os modelos **Conceitual** e **Lógico** (DER) do **Sistema de Reserva de Salas e Laboratórios**, seguidos pela justificativa formal de que o esquema relacional atende à **Terceira Forma Normal (3FN)**.

---

## 1. Diagrama Entidade-Relacionamento (DER)

### 1.1 Modelo Conceitual (Mermaid ER Diagram)

```mermaid
erDiagram
    USUARIOS ||--o{ RESERVAS : "realiza"
    SALAS ||--o{ RESERVAS : "possui"
    SALAS ||--o{ SALA_RECURSO : "contém"
    RECURSOS ||--o{ SALA_RECURSO : "alocado_em"
    RESERVAS ||--o{ LOG_RESERVAS : "registra_auditoria"

    USUARIOS {
        int id_usuario PK
        varchar nome_usuario
    }

    SALAS {
        int id_sala PK
        varchar nome_sala UK
    }

    RECURSOS {
        int id_recurso PK
        varchar nome_recurso UK
    }

    SALA_RECURSO {
        int id_sala PK, FK
        int id_recurso PK, FK
        int unidades
    }

    RESERVAS {
        int id_reserva PK
        int id_sala FK
        int id_usuario FK
        tstzrange periodo
        status_reserva status
    }

    LOG_RESERVAS {
        bigint id_log PK
        int id_reserva
        op_code operation
        text detalhes
        timestamptz op_time
    }
```

### 1.2 Modelo Lógico (Relacional)

* **USUARIOS** (`id_usuario` [PK], `nome_usuario`)
* **SALAS** (`id_sala` [PK], `nome_sala` [UNIQUE])
* **RECURSOS** (`id_recurso` [PK], `nome_recurso` [UNIQUE])
* **SALA_RECURSO** (`id_sala` [PK, FK $\rightarrow$ `SALAS.id_sala`], `id_recurso` [PK, FK $\rightarrow$ `RECURSOS.id_recurso`], `unidades`)
* **RESERVAS** (`id_reserva` [PK], `id_sala` [FK $\rightarrow$ `SALAS.id_sala`], `id_usuario` [FK $\rightarrow$ `USUARIOS.id_usuario`], `periodo`, `status`)
* **LOG_RESERVAS** (`id_log` [PK], `id_reserva`, `operation`, `detalhes`, `op_time`)

> **Observação sobre `LOG_RESERVAS`:** Trata-se de uma tabela de auditoria mantida por *trigger*. Intencionalmente não possui chave estrangeira (`FOREIGN KEY`) apontando para `RESERVAS` para preservar o histórico imutável de operações mesmo que um registro físico seja removido.

---

## 2. Cardinalidades e Regras de Integridade

| Relacionamento | Cardinalidade | Regra de Negócio / Integridade Referencial |
| :--- | :---: | :--- |
| `USUARIOS` $\rightarrow$ `RESERVAS` | $1 : N$ | Um usuário pode realizar várias reservas, limitada pela regra de no máximo **3 reservas ativas futuras** simultâneas. `ON DELETE RESTRICT` impede excluir usuário com histórico. |
| `SALAS` $\rightarrow$ `RESERVAS` | $1 : N$ | Uma sala pode ter várias reservas ao longo do tempo, sem sobreposição de `periodo` quando `status = 'ATIVA'` (`EXCLUDE USING gist`). `ON DELETE RESTRICT` preserva o histórico. |
| `SALAS` $\leftrightarrow$ `RECURSOS` | $N : N$ | Resolvido pela entidade associativa `SALA_RECURSO`, armazenando a quantidade (`unidades > 0`). `ON DELETE CASCADE` remove o vínculo se a sala ou o recurso forem excluídos. |
| `RESERVAS` $\rightarrow$ `LOG_RESERVAS` | $1 : N$ (lógico) | Toda inserção, alteração ou cancelamento gera automaticamente um evento de auditoria via *trigger*. |

---

## 3. Justificativa de Conformidade com a Terceira Forma Normal (3FN)

Para que um esquema relacional esteja na **3FN**, ele deve satisfazer sequencialmente a **1FN**, a **2FN** e não possuir **dependências funcionais transitivas** de atributos não-chave em relação à chave primária.

### 3.1 Primeira Forma Normal (1FN)
* **Critério:** Todos os atributos devem conter apenas valores atômicos (indivisíveis) e não deve haver grupos repetitivos ou colunas multivaloradas.
* **Comprovação no esquema:**
  * Nenhum atributo armazena listas ou conjuntos de valores (por exemplo, os recursos de uma sala não ficam em uma lista na tabela `SALAS`, mas sim normalizados na tabela `SALA_RECURSO`).
  * O tipo `TSTZRANGE` em `RESERVAS.periodo` representa um único valor de domínio temporal contínuo no PostgreSQL, sendo atômico do ponto de vista relacional e de integridade (`EXCLUDE`).
  * Todas as tabelas possuem chave primária definida (`GENERATED ALWAYS AS IDENTITY` ou chave composta).

### 3.2 Segunda Forma Normal (2FN)
* **Critério:** Estar na 1FN e não possuir **dependências funcionais parciais** (todo atributo não-chave deve depender da chave primária inteira, e não apenas de parte dela).
* **Comprovação no esquema:**
  * Nas tabelas com chave primária simples (`USUARIOS`, `SALAS`, `RECURSOS`, `RESERVAS` e `LOG_RESERVAS`), a chave possui apenas um atributo; logo, não existe dependência parcial possível.
  * Na única tabela com chave primária composta, `SALA_RECURSO(id_sala, id_recurso)`, o único atributo não-chave é `unidades`. A quantidade de unidades depende tanto de **qual sala** quanto de **qual recurso** está sendo tratado ($\{id\_sala, id\_recurso\} \rightarrow unidades$), não dependendo isoladamente de `id_sala` nem de `id_recurso`.

### 3.3 Terceira Forma Normal (3FN)
* **Critério:** Estar na 2FN e não possuir **dependências funcionais transitivas** (nenhum atributo não-chave pode determinar outro atributo não-chave).
* **Comprovação tabela a tabela:**
  * **`USUARIOS(id_usuario, nome_usuario)`:** Possui apenas um atributo não-chave (`nome_usuario`), que depende diretamente de `id_usuario`.
  * **`SALAS(id_sala, nome_sala)`:** Possui apenas um atributo não-chave (`nome_sala`), dependente exclusivamente de `id_sala`.
  * **`RECURSOS(id_recurso, nome_recurso)`:** Possui apenas um atributo não-chave (`nome_recurso`), dependente exclusivamente de `id_recurso`.
  * **`SALA_RECURSO(id_sala, id_recurso, unidades)`:** Possui apenas um atributo não-chave (`unidades`), sem possibilidade de transitividade.
  * **`RESERVAS(id_reserva, id_sala, id_usuario, periodo, status)`:** Os atributos `id_sala` e `id_usuario` são apenas chaves estrangeiras; os dados descritivos da sala (`nome_sala`) e do usuário (`nome_usuario`) **não** são duplicados aqui, evitando que `id_reserva` $\rightarrow$ `id_sala` $\rightarrow$ `nome_sala` ocorra. Os atributos `periodo` e `status` dependem exclusivamente de `id_reserva`.
  * **`LOG_RESERVAS(id_log, id_reserva, operation, detalhes, op_time)`:** Cada atributo registra fatos específicos da ocorrência de auditoria identificada por `id_log` (qual reserva sofreu a ação, qual operação ocorreu, detalhes da transição e o carimbo de tempo), não havendo determinação funcional entre atributos não-chave.

**Conclusão:** Como todas as relações atendem à 1FN, eliminam dependências parciais (2FN) e não apresentam dependências transitivas entre atributos não-chave (3FN), o esquema encontra-se integralmente na **Terceira Forma Normal**.