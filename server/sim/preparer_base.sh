#!/usr/bin/env bash
# Crée (ou recrée) une base Postgres locale pour la simulation, avec les migrations du jeu.
# Deux façons :
#   1. Supabase local (Docker) : `cd server && npx supabase db reset`, puis
#      SIM_DB=postgresql://postgres:postgres@127.0.0.1:54322/postgres node simulation.mjs
#   2. Postgres nu (sans Docker) : ce script. Il ajoute une imitation minimale de Supabase
#      (schéma auth, auth.uid(), rôles anon/authenticated) puis applique les migrations.
# Refuse toute adresse qui n'est pas locale : la simulation ne doit jamais toucher la base en ligne.
set -euo pipefail
cd "$(dirname "$0")"

ADMIN_URL="${SIM_ADMIN_DB:-postgresql://postgres:postgres@localhost:5432/postgres}"
DB_NAME="${SIM_DB_NAME:-maddie_sim}"
case "$ADMIN_URL" in
  *@localhost[:/]*|*@127.0.0.1[:/]*) ;;
  *) echo "Refusé : $ADMIN_URL n'est pas une base locale." >&2; exit 1 ;;
esac
DB_URL="${ADMIN_URL%/*}/$DB_NAME"

psql "$ADMIN_URL" -q -c "drop database if exists $DB_NAME with (force)" -c "create database $DB_NAME"
psql "$DB_URL" -q -v ON_ERROR_STOP=1 -f supabase_shim.sql
for f in ../supabase/migrations/*.sql; do
  PGOPTIONS='-c client_min_messages=warning' psql "$DB_URL" -q -v ON_ERROR_STOP=1 -f "$f"
done
# Comme Supabase : les tables sont accessibles aux rôles de l'API, la RLS fait le tri.
psql "$DB_URL" -q -v ON_ERROR_STOP=1 -c \
  "grant select, insert, update, delete on all tables in schema public to anon, authenticated, service_role"
echo "Base prête : $DB_URL"
