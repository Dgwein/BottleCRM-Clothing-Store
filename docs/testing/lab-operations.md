# Guía del laboratorio de pruebas

## Dirección y acceso

- Aplicación: <http://192.168.1.74:5181/login>
- Cuenta permitida: `fake.email@fake.domain`
- En la pantalla de acceso, escribe ese correo y selecciona **Continue with email**. El modo de
  desarrollo inicia sesión directamente; no requiere SMTP, enlace, código ni contraseña.
- Organización de demostración: `Example Lab Workspace`.

El laboratorio usa datos ficticios. No introduzcas datos de clientes, archivos comerciales ni
credenciales personales. No se conecta a carpetas locales ni a Google Drive.

## Iniciar, detener y consultar el servicio

Conéctate al servidor como el usuario del laboratorio y ejecuta:

```bash
cd ~/python/CRM-stable/BottleCRM-Clothing-Store-native
./scripts/native-runtime.sh start
./scripts/native-runtime.sh status
```

Abre la dirección indicada arriba desde un equipo de la red local. Para detener BottleCRM:

```bash
cd ~/python/CRM-stable/BottleCRM-Clothing-Store-native
./scripts/native-runtime.sh stop
```

Para reconstruir el frontend después de actualizar código, desde la misma carpeta ejecuta
`./scripts/native-runtime.sh build` y luego `./scripts/native-runtime.sh restart`.

## Restablecer el laboratorio

Esto elimina irreversiblemente todos los registros de la base de datos del BottleCRM de pruebas,
incluidas cuentas, organizaciones, sesiones y datos comerciales. No crea respaldo. No borra los
archivos fuente del repositorio.

```bash
cd ~/python/CRM-stable/BottleCRM-Clothing-Store-native/backend
.venv/bin/python manage.py reset_test_lab --yes
.venv/bin/python manage.py migrate --noinput
.venv/bin/python manage.py seed_test_lab
cd ..
./scripts/native-runtime.sh restart
```

La cuenta ficticia y la organización de demostración se crean de nuevo con el segundo comando.

## Alcance de la prueba

Prueba navegación, inicio de sesión, administración del CRM y funciones que no requieran servicios
externos. El correo saliente y el inicio de sesión con Google no están configurados para este
laboratorio sin Internet. La aplicación escucha solo en la interfaz privada del servidor y no se
publica en Internet.
