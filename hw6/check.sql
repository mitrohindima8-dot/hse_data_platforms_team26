-- Показывает текущего пользователя, базу, схему и права на схему команды.
SELECT current_user,
       current_database(),
       current_schema(),
       has_schema_privilege('team26', 'USAGE') AS can_use,
       has_schema_privilege('team26', 'CREATE') AS can_create;
