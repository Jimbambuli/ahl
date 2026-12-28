//! Objects of the broker on the bus: what a call to one of them is, by the interfaces the broker named (D-Bus' introspection XML), and what is answered
//! here without it: introspection, the peer's calls, and everything that is not of a form the interfaces name.

use base::bus::{body, zvariant::Value, Message};
use base::{Failed, Result};
use std::collections::{BTreeSet, HashMap};
use zbus::names::InterfaceName;

const PROPERTIES: &str = "org.freedesktop.DBus.Properties";
const INTROSPECTABLE: &str = "org.freedesktop.DBus.Introspectable";
const PEER: &str = "org.freedesktop.DBus.Peer";
const DOCTYPE: &str =
    "<!DOCTYPE node PUBLIC \"-//freedesktop//DTD D-BUS Object Introspection 1.0//EN\" \"http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd\">\n";
const STANDARD: &str = "<interface name=\"org.freedesktop.DBus.Properties\"><method name=\"Get\"><arg type=\"s\" direction=\"in\"/><arg type=\"s\" direction=\"in\"/>\
<arg type=\"v\" direction=\"out\"/></method><method name=\"GetAll\"><arg type=\"s\" direction=\"in\"/><arg type=\"a{sv}\" direction=\"out\"/></method><method name=\"Set\">\
<arg type=\"s\" direction=\"in\"/><arg type=\"s\" direction=\"in\"/><arg type=\"v\" direction=\"in\"/></method><signal name=\"PropertiesChanged\"><arg type=\"s\"/>\
<arg type=\"a{sv}\"/><arg type=\"as\"/></signal></interface><interface name=\"org.freedesktop.DBus.Introspectable\"><method name=\"Introspect\"><arg type=\"s\" \
direction=\"out\"/></method></interface><interface name=\"org.freedesktop.DBus.Peer\"><method name=\"Ping\"/><method name=\"GetMachineId\"><arg type=\"s\" \
direction=\"out\"/></method></interface>";

#[derive(Debug, Default)]
pub struct Interface {
    pub name: String,
    /// the element as it came
    xml: String,
    /// the types of what a method takes
    methods: HashMap<String, String>,
    /// readable, writable
    properties: HashMap<String, (bool, bool)>,
}

/// The interfaces of the broker's XML: elements and attributes, as D-Bus' introspection has them.
pub fn interfaces(xml: &str) -> Result<Vec<Interface>> {
    let broken = || Failed::new("interfaces that are not readable");
    let (mut all, mut now, mut method, mut at) = (vec![], None::<(Interface, usize)>, None::<String>, 0);
    while let Some(begin) = xml[at..].find('<').map(|i| at + i) {
        let rest = &xml[begin..];
        if rest.starts_with("<!--") {
            at = begin + rest.find("-->").ok_or_else(broken)? + 3;
            continue;
        }
        let end = begin + end_of_tag(rest).ok_or_else(broken)?;
        let tag = &xml[begin + 1..end];
        at = end + 1;
        let (element, attributes) = tag.split_at(tag.find([' ', '\t', '\n']).unwrap_or(tag.len()));
        let empty = tag.ends_with('/');
        let get = |name: &str| attribute(attributes, name);
        let name = || get("name").filter(|n| !n.is_empty()).map(str::to_string).ok_or_else(broken);
        match (element.trim_end_matches('/'), &mut now) {
            ("interface", None) => {
                let name = name()?;
                InterfaceName::try_from(&*name).map_err(|_| broken())?;
                now = Some((Interface { name, ..Interface::default() }, begin));
                if !empty {
                    continue;
                }
                finish(&mut now, &mut all, &xml[..at]);
            }
            ("", Some(_)) if element == "/interface" => finish(&mut now, &mut all, &xml[..at]),
            ("/interface", Some(_)) => finish(&mut now, &mut all, &xml[..at]),
            ("method", Some((i, _))) => {
                let name = name()?;
                i.methods.insert(name.clone(), String::new());
                method = (!empty).then_some(name);
            }
            ("/method", _) => method = None,
            ("arg", Some((i, _))) => {
                if let Some(takes) = method.as_ref().and_then(|m| i.methods.get_mut(m)).filter(|_| get("direction") != Some("out")) {
                    *takes += get("type").ok_or_else(broken)?;
                }
            }
            ("property", Some((i, _))) => {
                let access = get("access").ok_or_else(broken)?;
                i.properties.insert(name()?, (access.contains("read"), access.contains("write")));
            }
            _ => {}
        }
    }
    if now.is_some() || all.is_empty() {
        Err(broken())
    } else {
        Ok(all)
    }
}

fn finish(now: &mut Option<(Interface, usize)>, all: &mut Vec<Interface>, until: &str) {
    if let Some((i, begin)) = now.take() {
        all.push(Interface { xml: until[begin..].into(), ..i });
    }
}

/// Where the tag at the start of XML ends, past what is quoted.
fn end_of_tag(xml: &str) -> Option<usize> {
    let mut quote = None;
    xml.char_indices().find_map(|(i, c)| {
        match quote {
            Some(q) if q == c => quote = None,
            Some(_) => {}
            None if c == '"' || c == '\'' => quote = Some(c),
            None if c == '>' => return Some(i),
            None => {}
        }
        None
    })
}

fn attribute<'a>(attributes: &'a str, name: &str) -> Option<&'a str> {
    let mut rest = attributes.trim_start();
    while let Some((key, after)) = rest.split_once('=') {
        let after = after.trim_start();
        let quote = after.chars().next().filter(|c| matches!(c, '"' | '\''))?;
        let (value, left) = after[1..].split_once(quote)?;
        if key.trim() == name {
            return Some(value);
        }
        rest = left.trim_start();
    }
    None
}

/// What becomes of a call.
#[derive(Debug, PartialEq)]
pub enum Verdict {
    /// it is the broker's, for the registration with this number
    Broker(i32),
    Nothing,
    Text(String),
    /// an error's name (after org.freedesktop.DBus.Error.) and text
    Refuse(&'static str, String),
}

/// The call M, to an object with the interfaces HERE (with the numbers of their registrations) and the objects BELOW it.
pub fn call(m: &Message, here: &[(i32, &Interface)], below: &BTreeSet<&str>) -> Verdict {
    let header = m.header();
    let member = header.member().map(|m| m.as_str()).unwrap_or_default();
    let interface = header.interface().map(|i| i.as_str());
    let unknown = |what: &str| Verdict::Refuse("UnknownMethod", format!("no {what}"));
    match (interface, member) {
        (Some(PEER), "Ping") => return Verdict::Nothing,
        (Some(PEER), "GetMachineId") => {
            let id = std::fs::read_to_string("/etc/machine-id").or_else(|_| std::fs::read_to_string("/var/lib/dbus/machine-id"));
            return id.map_or_else(|e| Verdict::Refuse("Failed", e.to_string()), |id| Verdict::Text(id.trim().into()));
        }
        (Some(INTROSPECTABLE), "Introspect") if !here.is_empty() || !below.is_empty() => return Verdict::Text(introspection(here, below)),
        _ if here.is_empty() => return Verdict::Refuse("UnknownObject", "no such object".into()),
        (Some(PROPERTIES), _) => return property(m, member, here),
        _ => {}
    }
    let found = here.iter().filter(|(_, i)| interface.is_none_or(|n| n == i.name)).find_map(|(id, i)| i.methods.get(member).map(|takes| (*id, takes)));
    let Some((id, takes)) = found else { return unknown(&format!("method {member}")) };
    let given = m.body().signature().to_string_no_parens();
    if given == *takes {
        Verdict::Broker(id)
    } else {
        Verdict::Refuse("InvalidArgs", format!("{member} takes ({takes}), not ({given})"))
    }
}

fn property(m: &Message, member: &str, here: &[(i32, &Interface)]) -> Verdict {
    let refuse = |text: String| Verdict::Refuse("InvalidArgs", text);
    let given = m.body().signature().to_string_no_parens();
    let (interface, name) = match (member, &*given) {
        ("GetAll", "s") => (body::<String>(m).ok(), None),
        ("Get", "ss") => body::<(String, String)>(m).map_or((None, None), |(i, n)| (Some(i), Some(n))),
        ("Set", "ssv") => {
            let b = m.body();
            b.deserialize::<(&str, &str, Value)>().map_or((None, None), |(i, n, _)| (Some(i.into()), Some(n.into())))
        }
        ("GetAll" | "Get" | "Set", _) => return refuse(format!("{member} does not take ({given})")),
        _ => return Verdict::Refuse("UnknownMethod", format!("no method {member}")),
    };
    let Some((id, i)) = here.iter().find(|(_, i)| Some(&i.name) == interface.as_ref()) else {
        return refuse(format!("no interface {}", interface.unwrap_or_default()));
    };
    let Some(name) = name else { return Verdict::Broker(*id) };
    match i.properties.get(&name) {
        Some((true, _)) if member == "Get" => Verdict::Broker(*id),
        Some((_, true)) if member == "Set" => Verdict::Broker(*id),
        Some(_) => refuse(format!("the property {name} cannot be {}", if member == "Get" { "read" } else { "written" })),
        None => refuse(format!("no property {name}")),
    }
}

fn introspection(here: &[(i32, &Interface)], below: &BTreeSet<&str>) -> String {
    let own: String = here.iter().map(|(_, i)| &*i.xml).collect();
    let nodes: Vec<String> = below.iter().map(|n| format!("<node name=\"{n}\"/>")).collect();
    let nodes = nodes.concat();
    format!("{DOCTYPE}<node>{}{own}{nodes}</node>\n", if here.is_empty() { "" } else { STANDARD })
}

#[cfg(test)]
mod tests {
    use super::*;
    use base::bus::zvariant::DynamicType;

    const XML: &str = "<!DOCTYPE node><node><!-- <interface name='no.No'> --><interface name='a.B'><method name='Go'><arg type='i' direction='in'/><arg name=\"x>y\" type='as'/>
        <arg type='u' direction='out'/></method><method name='Stop'/><property name='P' type='s' access='read'/><property name='W' type='s' access='readwrite'>
        <annotation name='c' value='d'/></property><signal name='S'><arg type='u'/></signal></interface><interface name=\"a.C\"/></node>";

    fn message(interface: &str, member: &str, body: &(impl serde::Serialize + DynamicType)) -> Message {
        let m = Message::method_call("/a", member).unwrap();
        if interface.is_empty() { m } else { m.interface(interface).unwrap() }.build(body).unwrap()
    }

    #[test]
    fn what_the_xml_names() {
        let all = interfaces(XML).unwrap();
        assert_eq!(all.iter().map(|i| &*i.name).collect::<Vec<_>>(), ["a.B", "a.C"]);
        assert_eq!((&*all[0].methods["Go"], &*all[0].methods["Stop"], all[0].methods.len()), ("ias", "", 2));
        assert_eq!((all[0].properties["P"], all[0].properties["W"]), ((true, false), (true, true)));
        assert!(all[0].xml.starts_with("<interface name='a.B'>") && all[0].xml.ends_with("</interface>") && all[1].xml == "<interface name=\"a.C\"/>");
        for bad in [
            "",
            "<node/>",
            "x",
            "<node><interface name='a.B'>",
            "<interface name='a.B",
            "<interface/>",
            "<interface name='a'/>",
            "<interface name='a.B'><method/></interface>",
            "<!-- ",
        ] {
            assert!(interfaces(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn what_a_call_is() {
        let all = interfaces(XML).unwrap();
        let (here, none) = ([(7, &all[0]), (8, &all[1])], BTreeSet::new());
        let on = |m: Message| call(&m, &here, &none);
        let refused = |v: Verdict| if let Verdict::Refuse(name, _) = v { name } else { "" };
        let list = vec!["x"];
        assert_eq!((on(message("a.B", "Go", &(1i32, &list))), on(message("", "Stop", &()))), (Verdict::Broker(7), Verdict::Broker(7)));
        assert_eq!(refused(on(message("a.B", "Go", &(1u32, &list)))), "InvalidArgs");
        assert_eq!((refused(on(message("a.C", "Go", &(1i32, &list)))), refused(on(message("a.B", "S", &())))), ("UnknownMethod", "UnknownMethod"));
        let of = |member: &str, i: &str, p: &str| on(message(PROPERTIES, member, &(i, p)));
        assert_eq!((of("Get", "a.B", "P"), on(message(PROPERTIES, "GetAll", &("a.C",)))), (Verdict::Broker(7), Verdict::Broker(8)));
        let set = |p: &str| on(message(PROPERTIES, "Set", &("a.B", p, Value::from("x"))));
        assert_eq!((set("W"), refused(set("P"))), (Verdict::Broker(7), "InvalidArgs"));
        assert!(["N", ""].iter().all(|p| refused(of("Get", "a.B", p)) == "InvalidArgs") && refused(of("Get", "a.D", "P")) == "InvalidArgs");
        assert_eq!((refused(of("GetAll", "a.B", "P")), refused(of("Other", "a.B", "P"))), ("InvalidArgs", "UnknownMethod"));
        assert_eq!(on(message(PEER, "Ping", &())), Verdict::Nothing);
        let Verdict::Text(xml) = on(message(INTROSPECTABLE, "Introspect", &())) else { panic!() };
        assert_eq!(interfaces(&xml).unwrap().len(), 5);
        // an object that is only above others, and none at all
        let above = |m: &Message, below: &[&'static str]| call(m, &[], &below.iter().copied().collect());
        let Verdict::Text(xml) = above(&message(INTROSPECTABLE, "Introspect", &()), &["b"]) else { panic!() };
        assert!(xml.ends_with("<node><node name=\"b\"/></node>\n"));
        assert_eq!(refused(above(&message(INTROSPECTABLE, "Introspect", &()), &[])), "UnknownObject");
        assert_eq!(refused(above(&message("a.B", "Stop", &()), &["b"])), "UnknownObject");
    }
}
