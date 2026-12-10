# Mis vehículos

App web (PWA) para llevar los gastos y el mantenimiento de los vehículos: gasolina, taller, ITV, presión, neumáticos, cadena, accesorios e impuestos y seguros. Mismo sistema que *La compra*: Supabase + GitHub Pages, entrada con nombre y código de garaje.

Cada cambio se copia a la hoja de Google «Seguimiento Vehículos» y las facturas a la carpeta de Drive «Facturas vehículos».

## Archivos
- `index.html`: la app completa.
- `config.js`: URL y clave pública (publishable) de Supabase.
- `supabase/setup.sql`: tablas, permisos, almacenamiento, histórico y envío a la hoja. Se ejecuta una vez en el SQL Editor de Supabase.
- `google/Codigo.gs`: script de la hoja (Extensiones → Apps Script) que recibe los cambios y guarda las facturas en Drive.

La clave secreta de Supabase (service_role) **no** va en este repositorio: solo en las propiedades del script de Google.
