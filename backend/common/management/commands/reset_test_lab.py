from django.conf import settings
from django.core.management.base import BaseCommand, CommandError
from django.db import connection, transaction


TEST_EMAIL = "fake.email@fake.domain"


class Command(BaseCommand):
    help = "Irreversibly clear all application data in the isolated test lab."

    def add_arguments(self, parser):
        parser.add_argument(
            "--yes",
            action="store_true",
            help="Confirm irreversible deletion of all application rows.",
        )

    def handle(self, *args, **options):
        if not (
            settings.DEBUG
            and settings.IS_DEV_ENV
            and settings.MAGIC_LINK_DEV_BYPASS
            and settings.MAGIC_LINK_DEV_BYPASS_EMAILS == frozenset({TEST_EMAIL})
        ):
            raise CommandError(
                "Refusing to reset: this command is restricted to the isolated "
                "development lab with only the synthetic account allowlisted."
            )
        if not options["yes"]:
            raise CommandError(
                "This deletes every application row without a backup. Rerun with --yes."
            )

        # Django's flush omits legacy catalog_attribute, which still has a
        # foreign key into organization. Truncate every table in the active
        # application schema together so that unmanaged tables are cleared too.
        # Preserve django_migrations, which records schema state, not user data.
        with transaction.atomic():
            with connection.cursor() as cursor:
                cursor.execute(
                    "SELECT tablename FROM pg_tables "
                    "WHERE schemaname = current_schema() AND tablename <> %s",
                    ["django_migrations"],
                )
                tables = [row[0] for row in cursor.fetchall()]
                if not tables:
                    raise CommandError("No application tables found; refusing to reset.")
                quoted = ", ".join(
                    connection.ops.quote_name(table) for table in tables
                )
                cursor.execute(f"TRUNCATE TABLE {quoted} RESTART IDENTITY CASCADE")

        self.stdout.write(
            self.style.SUCCESS(
                f"Cleared {len(tables)} application tables; schema and migrations preserved."
            )
        )
