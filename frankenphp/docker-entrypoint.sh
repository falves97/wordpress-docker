#!/bin/sh

if [ "$1" = 'frankenphp' ] || [ "$1" = 'php' ] ; then
  if [ "$(cat composer.json)" = '{}' ]; then

    rm -Rf tmp/
    composer create-project roots/bedrock tmp --prefer-dist --no-progress --no-interaction --no-install

    cd tmp || exit
    rm -f .gitignore
    cp -Rp . ..
    cd - || exit
    rm -Rf tmp/

    cp .env.example .env
  fi

	if [ -z "$(ls -A 'vendor/' 2>/dev/null)" ]; then
		composer install --prefer-dist --no-progress --no-interaction
	fi

  echo 'Waiting for database to be ready...'
  ATTEMPTS_LEFT_TO_REACH_DATABASE=60
  until [ $ATTEMPTS_LEFT_TO_REACH_DATABASE -eq 0 ] || DATABASE_ERROR=$(wp db check --ssl=false 2>&1); do
    sleep 1
    ATTEMPTS_LEFT_TO_REACH_DATABASE=$((ATTEMPTS_LEFT_TO_REACH_DATABASE - 1))
    echo "Still waiting for database to be ready... Or maybe the database is not reachable. $ATTEMPTS_LEFT_TO_REACH_DATABASE attempts left."
  done

  if [ $ATTEMPTS_LEFT_TO_REACH_DATABASE -eq 0 ]; then
    echo 'The database is not up or not reachable:'
    echo "$DATABASE_ERROR"
    exit 1
  else
    echo 'The database is now ready and reachable'
  fi

  if ! wp core is-installed 2>/dev/null; then
    echo "WP is not installed. Let's try installing it."
    wp core install --url="${WP_HOME}" --title=Wordpress --admin_user=admin --admin_password=strong_pass --admin_email=admin@email.com --locale=pt_BR --skip-email
    echo "Downloading and activating pt_BR language pack..."
    # Força o download e a ativação do idioma logo após instalar
    wp language core install pt_BR
    wp site switch-language pt_BR
  fi
fi

exec docker-php-entrypoint "$@"