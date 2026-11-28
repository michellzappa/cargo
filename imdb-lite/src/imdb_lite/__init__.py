"""Standalone title search and discovery backed by TMDB."""

from .integration import CargoCtlClient, CargoIntegrationError, integrate_title_v1

__version__ = "0.1.0"

__all__ = ["CargoCtlClient", "CargoIntegrationError", "integrate_title_v1", "__version__"]
