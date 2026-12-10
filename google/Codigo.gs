/**
 * Mis vehículos · copia automática en Google Sheets y facturas en Drive.
 *
 * Supabase avisa a este script cada vez que se crea, cambia o borra algo en la app,
 * y el script lo escribe en la pestaña que toca de la hoja "Seguimiento Vehículos".
 * Las facturas se guardan en la carpeta de Drive "Facturas vehículos".
 *
 * Instalación: ver README.md del repositorio (paso 3).
 * Solo hay que añadir UNA propiedad (Configuración del proyecto > Propiedades del script):
 *   SUPABASE_SERVICE_KEY  la clave "secret" (o "service_role") de Supabase; solo la ve este script
 * El SECRETO se crea solo al ejecutar autorizar(), que además escribe la orden SQL para Supabase.
 */

const HOJA_ID = '18IFuFe2Y4Na7HrDaH88dGzTbLM0LGD60IjDWje7M-1o';
const CARPETA_FACTURAS = 'Facturas vehículos';
const SUPABASE_URL = 'https://xofeeithntvvorsjthyx.supabase.co';

// Pestaña y columnas (1 = A) de cada categoría. Las columnas calculadas no se tocan.
const PESTANAS = {
  gasolina:   { hoja: 'Gasolina', id: 12, cols: { fecha: 1, vehiculo: 2, km: 3, precio_litro: 4, importe: 5, lleno: 6, notas: 11 } },
  taller:     { hoja: 'Taller', id: 10, cols: { fecha: 1, vehiculo: 2, tipo: 3, concepto: 4, proveedor: 5, km: 6, importe: 7, factura: 8, notas: 9 } },
  itv:        { hoja: 'ITV', id: 11, cols: { fecha: 1, vehiculo: 2, proveedor: 3, importe: 4, resultado: 5, proxima: 6, factura: 9, notas: 10 } },
  neumaticos: { hoja: 'Neumáticos', id: 10, cols: { fecha: 1, vehiculo: 2, ruedas: 3, modelo: 4, proveedor: 5, km: 6, importe: 7, factura: 8, notas: 9 } },
  presion:    { hoja: 'Presión', id: 7, cols: { fecha: 1, vehiculo: 2, presion_del: 3, presion_tras: 4, notas: 6 } },
  cadena:     { hoja: 'Cadena', id: 7, cols: { fecha: 1, vehiculo: 2, km: 3, notas: 6 } },
  accesorios: { hoja: 'Accesorios', id: 6, cols: { fecha: 1, vehiculo: 2, concepto: 3, importe: 4, notas: 5 } },
  impuestos:  { hoja: 'Impuestos y seguros', id: 10, cols: { fecha: 1, vehiculo: 2, tipo: 3, concepto: 4, proveedor: 5, importe: 6, proxima: 7, factura: 8, notas: 9 } }
};

const VEHICULOS = {
  hoja: 'Vehículos', id: 14,
  cols: { nombre: 1, tipo: 2, modelo: 3, matricula: 4, fecha_compra: 5, precio_compra: 6, presion_del: 7, presion_tras: 8,
          presion_meses: 9, itv_aviso_meses: 10, cadena_km: 11, cadena_recordatorio_km: 12, activo: 13 }
};

const CAMPOS_FECHA = ['fecha', 'proxima', 'fecha_compra'];

function doGet() {
  return ContentService.createTextOutput('Mis vehículos: script activo');
}

function doPost(e) {
  const datos = JSON.parse(e.postData.contents);
  const props = PropertiesService.getScriptProperties();
  if (!datos.secreto || datos.secreto !== props.getProperty('SECRETO')) {
    return ContentService.createTextOutput('secreto incorrecto');
  }
  const lock = LockService.getScriptLock();
  lock.waitLock(30000);
  try {
    const libro = SpreadsheetApp.openById(HOJA_ID);
    if (datos.tabla === 'vehiculos') guardarVehiculo(libro, datos);
    if (datos.tabla === 'registros') guardarRegistro(libro, datos);
    SpreadsheetApp.flush();
  } finally {
    lock.releaseLock();
  }
  return ContentService.createTextOutput('ok');
}

// ---------- Vehículos ----------
function guardarVehiculo(libro, datos) {
  const hoja = libro.getSheetByName(VEHICULOS.hoja);
  const fila = datos.fila;
  const n = buscarFila(hoja, VEHICULOS.id, fila.id);
  if (datos.accion === 'DELETE') { if (n) hoja.deleteRow(n); return; }
  const destino = n || primeraFilaLibre(hoja);
  escribir(hoja, destino, VEHICULOS.cols, fila, null);
  hoja.getRange(destino, VEHICULOS.id).setValue(fila.id);
  // Si cambia el nombre, se actualiza en todas las pestañas
  const antes = datos.anterior;
  if (antes && antes.nombre && antes.nombre !== fila.nombre) {
    Object.keys(PESTANAS).forEach(function (cat) {
      const h = libro.getSheetByName(PESTANAS[cat].hoja);
      const ultima = h.getLastRow();
      if (ultima < 2) return;
      const rango = h.getRange(2, 2, ultima - 1, 1);
      const valores = rango.getValues().map(function (r) { return [r[0] === antes.nombre ? fila.nombre : r[0]]; });
      rango.setValues(valores);
    });
  }
}

// ---------- Registros ----------
function guardarRegistro(libro, datos) {
  const fila = datos.fila;
  const antes = datos.anterior;
  // Si cambió de categoría, se borra de la pestaña antigua
  if (antes && antes.categoria !== fila.categoria) borrarDe(libro, antes.categoria, antes.id);
  if (datos.accion === 'DELETE') { borrarDe(libro, fila.categoria, fila.id); return; }

  const conf = PESTANAS[fila.categoria];
  const hoja = libro.getSheetByName(conf.hoja);
  const n = buscarFila(hoja, conf.id, fila.id);
  const destino = n || primeraFilaLibre(hoja);
  const valores = Object.assign({}, fila, { vehiculo: nombreVehiculo(libro, fila.vehiculo_id) });
  escribir(hoja, destino, conf.cols, valores, ['factura']);
  hoja.getRange(destino, conf.id).setValue(fila.id);

  if (conf.cols.factura) {
    const celda = hoja.getRange(destino, conf.cols.factura);
    if (!fila.factura_path) {
      celda.clearContent(); celda.clearNote();
    } else if (celda.getNote() !== fila.factura_path) {
      const url = guardarFactura(fila, valores.vehiculo);
      if (url) {
        celda.setFormula('=HYPERLINK("' + url + '","Ver factura")');
        celda.setNote(fila.factura_path);
      }
    }
  }
}

function borrarDe(libro, categoria, id) {
  const conf = PESTANAS[categoria];
  if (!conf) return;
  const hoja = libro.getSheetByName(conf.hoja);
  const n = buscarFila(hoja, conf.id, id);
  if (n) hoja.deleteRow(n);
}

function nombreVehiculo(libro, vehiculoId) {
  const hoja = libro.getSheetByName(VEHICULOS.hoja);
  const n = buscarFila(hoja, VEHICULOS.id, vehiculoId);
  return n ? hoja.getRange(n, VEHICULOS.cols.nombre).getValue() : '';
}

// ---------- Facturas en Drive ----------
function guardarFactura(fila, vehiculo) {
  const props = PropertiesService.getScriptProperties();
  const base = props.getProperty('SUPABASE_URL') || SUPABASE_URL;
  const clave = props.getProperty('SUPABASE_SERVICE_KEY');
  if (!base || !clave) return null;
  const resp = UrlFetchApp.fetch(base + '/storage/v1/object/facturas/' + encodeURI(fila.factura_path), {
    headers: { Authorization: 'Bearer ' + clave, apikey: clave },
    muteHttpExceptions: true
  });
  if (resp.getResponseCode() !== 200) return null;
  const ext = (fila.factura_path.split('.').pop() || 'pdf').toLowerCase();
  const nombre = [fila.fecha, vehiculo, fila.concepto || fila.proveedor || fila.categoria].filter(String).join(' · ') + '.' + ext;
  const archivo = carpetaFacturas().createFile(resp.getBlob().setName(nombre));
  return archivo.getUrl();
}

function carpetaFacturas() {
  const props = PropertiesService.getScriptProperties();
  const id = props.getProperty('CARPETA_ID');
  if (id) { try { return DriveApp.getFolderById(id); } catch (err) { /* se creó otra vez abajo */ } }
  const existentes = DriveApp.getFoldersByName(CARPETA_FACTURAS);
  const carpeta = existentes.hasNext() ? existentes.next() : DriveApp.createFolder(CARPETA_FACTURAS);
  props.setProperty('CARPETA_ID', carpeta.getId());
  return carpeta;
}

// ---------- Utilidades ----------
function buscarFila(hoja, colId, id) {
  const ultima = hoja.getLastRow();
  if (ultima < 2 || !id) return null;
  const ids = hoja.getRange(2, colId, ultima - 1, 1).getValues();
  for (let i = 0; i < ids.length; i++) if (String(ids[i][0]) === String(id)) return i + 2;
  return null;
}

function primeraFilaLibre(hoja) {
  const ultima = Math.max(hoja.getLastRow(), 1);
  const col = hoja.getRange(1, 1, ultima, 1).getValues();
  for (let i = 1; i < col.length; i++) if (col[i][0] === '' || col[i][0] === null) return i + 1;
  return ultima + 1;
}

function escribir(hoja, fila, cols, valores, saltar) {
  Object.keys(cols).forEach(function (campo) {
    if (saltar && saltar.indexOf(campo) >= 0) return;
    let v = valores[campo];
    if (v === undefined || v === null) v = '';
    if (v !== '' && CAMPOS_FECHA.indexOf(campo) >= 0) {
      const p = String(v).split('-');
      v = new Date(Number(p[0]), Number(p[1]) - 1, Number(p[2]));
    }
    if (campo === 'tipo' && cols === VEHICULOS.cols) v = v || 'Coche';
    hoja.getRange(fila, cols[campo]).setValue(v);
  });
}

// Ejecuta esta función una vez desde el editor para conceder permisos y crear la carpeta.
function autorizar() {
  SpreadsheetApp.openById(HOJA_ID).getName();
  carpetaFacturas();
  UrlFetchApp.fetch('https://www.google.com', { muteHttpExceptions: true });
  const props = PropertiesService.getScriptProperties();
  let secreto = props.getProperty('SECRETO');
  if (!secreto) { secreto = Utilities.getUuid().replace(/-/g, ''); props.setProperty('SECRETO', secreto); }
  Logger.log('Permisos concedidos. Carpeta de facturas: ' + carpetaFacturas().getUrl());
  Logger.log(props.getProperty('SUPABASE_SERVICE_KEY') ? 'Clave de Supabase: OK' : 'FALTA la propiedad SUPABASE_SERVICE_KEY');
  Logger.log('Orden para Supabase (paso 5), cambia PEGA_AQUI_LA_URL_EXEC por la URL de la implementación:\n' +
    "update sync_config set url = 'PEGA_AQUI_LA_URL_EXEC', secreto = '" + secreto + "' where id = 1;");
}
