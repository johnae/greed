//! `greed.image`: images for marks to show, e.g. a picture in a note.

use std::sync::Arc;

use mlua::{IntoLuaMulti, Lua, Table, Value};

use super::arity::NoArgs;
use super::jobs::{self, Output};
use super::{state, state_mut};
use crate::image::{Image, ImageId};
use crate::registry::PluginId;

type LuaResult<T> = mlua::Result<T>;

/// Keeps `image` for marks to show, as `owner`'s, returning its id, or nil
/// and why not.
fn keep(
    lua: &Lua,
    owner: &PluginId,
    image: Result<Image, crate::image::Error>,
) -> LuaResult<mlua::MultiValue> {
    match image {
        Ok(image) => {
            let state = &mut *state_mut(lua);
            let id = state.editor.images_mut().insert(Arc::new(image));
            state.owned.image(id, owner.clone());
            id.0.into_lua_multi(lua)
        }
        Err(err) => (Value::Nil, err.to_string()).into_lua_multi(lua),
    }
}

/// What `greed.image.fit` gives back: the PNG and its size, or nil and why
/// not.
pub(super) fn fitted_to_lua(
    lua: &Lua,
    fitted: Result<Image, String>,
) -> LuaResult<mlua::MultiValue> {
    match fitted {
        Ok(image) => {
            let t = lua.create_table()?;
            t.set("png", lua.create_string(&*image.png)?)?;
            t.set("width", image.width)?;
            t.set("height", image.height)?;
            t.into_lua_multi(lua)
        }
        Err(why) => (Value::Nil, why).into_lua_multi(lua),
    }
}

pub(super) fn module(lua: &Lua, owner: &PluginId) -> LuaResult<Table> {
    let image = lua.create_table()?;
    let o = owner.clone();
    image.set(
        "load",
        lua.create_function(move |lua, path: String| {
            super::secrets::guard(lua, std::path::Path::new(&path))?;
            match std::fs::File::open(&path).and_then(crate::image::file_bytes) {
                Ok(bytes) => keep(lua, &o, Image::from_file_bytes(&bytes)),
                Err(err) => (Value::Nil, format!("can't read {path}: {err}")).into_lua_multi(lua),
            }
        })?,
    )?;
    let o = owner.clone();
    image.set(
        "decode",
        lua.create_function(move |lua, bytes: mlua::LuaString| {
            keep(lua, &o, Image::from_file_bytes(&bytes.as_bytes()))
        })?,
    )?;
    let fit = lua.create_function(|lua, (bytes, longest): (mlua::LuaString, u32)| {
        let bytes = bytes.as_bytes().to_vec();
        Ok(jobs::start(lua, "greed.image.fit".to_owned(), move || {
            Output::Fitted(Image::fitted(&bytes, longest).map_err(|err| err.to_string()))
        }))
    })?;
    image.set("fit", jobs::waiting(lua, "greed.image.fit", fit)?)?;
    let jpeg = lua.create_function(|lua, (bytes, longest): (mlua::LuaString, u32)| {
        let bytes = bytes.as_bytes().to_vec();
        Ok(jobs::start(lua, "greed.image.jpeg".to_owned(), move || {
            Output::Jpeg(Image::jpeg(&bytes, longest).map_err(|err| err.to_string()))
        }))
    })?;
    image.set("jpeg", jobs::waiting(lua, "greed.image.jpeg", jpeg)?)?;
    image.set(
        "size",
        lua.create_function(|lua, id: u64| {
            let state = state(lua);
            Ok(state
                .editor
                .images()
                .get(ImageId(id))
                .map(|i| (i.width, i.height))
                .unzip())
        })?,
    )?;
    // Only the plugin's own images: another's could come from a file this
    // one may not read.
    let o = owner.clone();
    image.set(
        "png",
        lua.create_function(move |lua, id: u64| {
            let id = ImageId(id);
            let state = state(lua);
            if !state.owned.keeps_image(id, &o) {
                return Ok(None);
            }
            let png = state.editor.images().get(id).map(|i| i.png.clone());
            drop(state);
            png.map(|png| lua.create_string(&*png)).transpose()
        })?,
    )?;
    image.set(
        "cells",
        lua.create_function(|lua, id: u64| {
            let state = state(lua);
            let cell = state.editor.cell_size();
            Ok(state
                .editor
                .images()
                .get(ImageId(id))
                .map(|i| i.cells(cell))
                .unzip())
        })?,
    )?;
    image.set(
        "cell_size",
        lua.create_function(|lua, NoArgs| Ok(state(lua).editor.cell_size()))?,
    )?;
    image.set(
        "forget",
        lua.create_function(|lua, id: u64| {
            let state = &mut *state_mut(lua);
            state.editor.images_mut().remove(ImageId(id));
            state.owned.forget_image(ImageId(id));
            Ok(())
        })?,
    )?;
    Ok(image)
}
