import os

import django
from celery import Celery

os.environ["DJANGO_SETTINGS_MODULE"] = "tasks"
SECRET_KEY = "disposable"
INSTALLED_APPS = []
django.setup()
queue = Celery("daily", broker="redis://redis/1", backend="redis://redis/2")


@queue.task
def check():
    from django.apps import apps
    return apps.ready
