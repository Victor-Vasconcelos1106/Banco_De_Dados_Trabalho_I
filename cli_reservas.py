
import sys
from datetime import datetime
from zoneinfo import ZoneInfo

import psycopg
from psycopg.types.range import Range

TZ_NAME = "America/Sao_Paulo"
TZ = ZoneInfo(TZ_NAME)


def get_connection() -> psycopg.Connection:
    return psycopg.connect(
        dbname="pmt",
        user="app_reservas",
        password="senha_segura_app",
    )


def extrair_mensagem_erro(err: psycopg.Error) -> str:
    if getattr(err, "diag", None) and err.diag.message_primary:
        return err.diag.message_primary
    return str(err).splitlines()[0]


def listar_agenda_dia(conn: psycopg.Connection) -> None:
    print("\n--- 1. LISTAR AGENDA DE UMA SALA NO DIA ---")
    try:
        id_sala = int(input("ID da sala: ").strip())
        dia_str = input("Data (AAAA-MM-DD): ").strip()
        dia = datetime.strptime(dia_str, "%Y-%m-%d").date()
    except ValueError:
        print("Entrada inválida. Informe um ID numérico e a data no formato AAAA-MM-DD.")
        return

    sql = """
        SELECT
            id_reserva,
            nome_sala,
            nome_usuario,
            inicio AT TIME ZONE %s AS inicio_local,
            fim AT TIME ZONE %s AS fim_local,
            status
        FROM v_agenda_dia
        WHERE id_sala = %s
          AND dia_reserva = %s
        ORDER BY inicio;
    """

    try:
        with conn.cursor() as cur:
            cur.execute(sql, (TZ_NAME, TZ_NAME, id_sala, dia))
            rows = cur.fetchall()

        if not rows:
            print(f"Nenhuma reserva ativa encontrada para a sala {id_sala} no dia {dia}.")
            return

        print(f"\nAgenda da sala {id_sala} ({rows[0][1]}) em {dia}:")
        print(f"{'ID':<6} | {'Início':<16} | {'Fim':<16} | {'Usuário':<30} | {'Status'}")
        print("-" * 85)
        for id_res, _nome_sala, nome_usuario, ini, fim, status in rows:
            print(
                f"{id_res:<6} | "
                f"{ini.strftime('%Y-%m-%d %H:%M'):<16} | "
                f"{fim.strftime('%Y-%m-%d %H:%M'):<16} | "
                f"{nome_usuario:<30} | "
                f"{status}"
            )
    except psycopg.Error as e:
        print(f"Erro ao consultar agenda: {extrair_mensagem_erro(e)}")


def criar_reserva(conn: psycopg.Connection) -> None:
    print("\n--- 2. CRIAR RESERVA ---")
    try:
        id_sala = int(input("ID da sala: ").strip())
        id_usuario = int(input("ID do usuário: ").strip())
        inicio_str = input("Início (AAAA-MM-DD HH:MM): ").strip()
        fim_str = input("Fim    (AAAA-MM-DD HH:MM): ").strip()

        inicio_dt = datetime.strptime(inicio_str, "%Y-%m-%d %H:%M").replace(tzinfo=TZ)
        fim_dt = datetime.strptime(fim_str, "%Y-%m-%d %H:%M").replace(tzinfo=TZ)
    except ValueError:
        print("Formato inválido. Use IDs inteiros e datas no formato AAAA-MM-DD HH:MM.")
        return

    periodo = Range(inicio_dt, fim_dt, bounds="[)")

    sql = "SELECT fn_criar_reserva(%s, %s, %s::tstzrange);"

    try:
        with conn.transaction():
            with conn.cursor() as cur:
                cur.execute(sql, (id_sala, id_usuario, periodo))
                novo_id = cur.fetchone()[0]
        print(f"Reserva criada com sucesso! ID da reserva: {novo_id}")
    except psycopg.Error as e:
        print(f"Não foi possível criar a reserva: {extrair_mensagem_erro(e)}")


def cancelar_reserva(conn: psycopg.Connection) -> None:
    print("\n--- 3. CANCELAR RESERVA ---")
    try:
        id_reserva = int(input("ID da reserva: ").strip())
        id_usuario = int(input("ID do usuário solicitante: ").strip())
    except ValueError:
        print("Entrada inválida. Informe IDs numéricos.")
        return

    sql = "SELECT fn_cancelar_reserva(%s, %s);"

    try:
        with conn.transaction():
            with conn.cursor() as cur:
                cur.execute(sql, (id_reserva, id_usuario))
                cancelada = cur.fetchone()[0]
        if cancelada:
            print(f"Reserva {id_reserva} cancelada com sucesso.")
    except psycopg.Error as e:
        print(f"Não foi possível cancelar a reserva: {extrair_mensagem_erro(e)}")


def relatorio_ocupacao_mensal(conn: psycopg.Connection) -> None:
    print("\n--- 4. RELATÓRIO DE OCUPAÇÃO POR SALA NO MÊS ---")
    mes_str = input("Mês de referência (AAAA-MM, ou Enter para todos): ").strip()

    try:
        with conn.cursor() as cur:
            if mes_str:
                mes_dt = datetime.strptime(mes_str + "-01", "%Y-%m-%d").replace(tzinfo=TZ)
                sql = """
                    SELECT
                        id_sala,
                        nome_sala,
                        (mes_referencia AT TIME ZONE %s)::date AS mes,
                        total_reservas,
                        taxa_ocupacao_diaria
                    FROM mv_ocupacao_mensal
                    WHERE mes_referencia = date_trunc('month', %s::timestamptz)
                    ORDER BY total_reservas DESC, id_sala ASC;
                """
                cur.execute(sql, (TZ_NAME, mes_dt))
            else:
                sql = """
                    SELECT
                        id_sala,
                        nome_sala,
                        (mes_referencia AT TIME ZONE %s)::date AS mes,
                        total_reservas,
                        taxa_ocupacao_diaria
                    FROM mv_ocupacao_mensal
                    WHERE mes_referencia IS NOT NULL
                    ORDER BY mes DESC, total_reservas DESC, id_sala ASC
                    LIMIT 30;
                """
                cur.execute(sql, (TZ_NAME,))

            rows = cur.fetchall()

        if not rows:
            print("Nenhum dado de ocupação encontrado para o filtro informado.")
            return

        print(f"\n{'Sala':<6} | {'Nome da Sala':<28} | {'Mês':<10} | {'Reservas':<8} | {'Taxa/Dia'}")
        print("-" * 78)
        for id_sala, nome_sala, mes, total, taxa in rows:
            mes_fmt = mes.strftime("%Y-%m") if mes else "-"
            print(f"{id_sala:<6} | {nome_sala:<28} | {mes_fmt:<10} | {total:<8} | {taxa}")
    except ValueError:
        print("Formato inválido. Use AAAA-MM (ex.: 2026-12).")
    except psycopg.Error as e:
        print(f"Erro ao consultar relatório de ocupação: {extrair_mensagem_erro(e)}")


def menu() -> None:
    try:
        conn = get_connection()
    except psycopg.Error as e:
        print(f"Falha ao conectar ao PostgreSQL: {extrair_mensagem_erro(e)}")
        sys.exit(1)

    with conn:
        while True:
            print("\n  SISTEMA DE RESERVA DE SALAS E LABORATÓRIOS  ")
            print("1. Listar agenda de uma sala em um dia")
            print("2. Criar reserva")
            print("3. Cancelar reserva")
            print("4. Exibir relatório de ocupação por sala no mês")
            print("0. Sair")

            opcao = input("Escolha uma opção: ").strip()

            if opcao == "1":
                listar_agenda_dia(conn)
            elif opcao == "2":
                criar_reserva(conn)
            elif opcao == "3":
                cancelar_reserva(conn)
            elif opcao == "4":
                relatorio_ocupacao_mensal(conn)
            elif opcao == "0":
                print("Encerrando...")
                break
            else:
                print("Opção inválida.")


if __name__ == "__main__":
    menu()
