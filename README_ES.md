# Vanilla Party Buffs

![WoW Forever](https://img.shields.io/badge/WoW-Forever-c79c6e)
![Interface](https://img.shields.io/badge/interface-16001-blue)
![Version](https://img.shields.io/badge/version-0.1.2-brightgreen)

Vanilla Party Buffs añade iconos de buffs y debuffs, barras de casteo y marcos de mascota a los marcos de party vanilla en WoW Forever.

## Language version
- [English](README.md)
- [Español](README_ES.md)

El addon funciona en español en los clientes en español y en inglés en el resto.

## Download
Descarga la [última versión](../../releases/latest) (`VanillaPartyBuffs-x.y.z.zip`) y sigue la guía de instalación de abajo.

## Install
**Requisitos:** solo WoW Forever.

1. Descomprime el zip.
2. Copia la carpeta `VanillaPartyBuffs` en:

```
World of Warcraft/_forever_/Interface/AddOns/VanillaPartyBuffs/
```

3. La carpeta debe llamarse exactamente `VanillaPartyBuffs`, igual que el archivo `.toc`. Conserva las carpetas incluidas `Libs/` y `Art/`.
4. Entra al juego o escribe `/reload`.

## Features

- Muestra **todos los buffs** y **solo los debuffs que puedes disipar** en cada miembro de la party.
- Filtra los buffs por tu clase, consumibles y buffs del mundo.
- Reproduce una alerta sonora mientras un miembro tiene un debuff que puedes disipar.
- Añade barras de casteo para cada miembro de la party.
- Muestra la mascota de cada miembro junto a su marco, con un fantasma cuando muere.
- Mueve mascotas y barras de casteo arrastrando, desde `/vpb move` o desde el modo de edición.
- Mantiene el espaciado de los marcos de party con animaciones suaves cuando cambia el grupo.
- Incluye un modo de prueba y guarda la configuración por personaje.
- Interfaz en inglés y español.

## Slash Commands

| Command | Description |
|---------|-------------|
| `/vpb` | Abre la ventana de opciones |
| `/vpb test` | Activa o desactiva el modo de prueba |
| `/vpb sound` | Prueba la alerta seleccionada |
| `/vpb move` | Coloca las mascotas y las barras de casteo |
| `/vpb dispel any` o `/vpb dispel mine` | Muestra todos los debuffs disipables, o solo los que tu clase puede disipar |
| `/vpb reset` | Restaura los valores predeterminados fuera de combate |
| `/vpb help` | Muestra los comandos disponibles |

El panel también está en Opciones > AddOns > Vanilla Party Buffs.

## Information

- Funciona con los marcos de party predeterminados, no con los de estilo banda.
- Los marcos de party no se pueden mover en combate: los iconos se limitan al espacio ya reservado y los que sobran aparecen al terminar la pelea.
- Comparte un panel del modo de edición con Buff Beacon cuando ambos están instalados.
- Para reportar un problema, abre un [issue](../../issues) con los pasos para reproducirlo. Si los marcos se mueven o parpadean, graba `/vpb movelog` y adjúntalo.

## Contribution

Las contribuciones son bienvenidas: abre un Pull Request en GitHub.

**¿Quieres agregar tu idioma?** Mira la guía paso a paso en [CONTRIBUTING.md](CONTRIBUTING.md) (en inglés).
