//! What a service has on the bus, as it said last: its objects, their interfaces and properties. Either all of an object manager
//! (org.freedesktop.DBus.ObjectManager) or single objects that were asked for. State only: the program sends the calls and gives in what comes.

use super::{body, is_below, Bus, Call, CallError, Message, Rule};
use crate::Result;
use std::collections::{BTreeMap, HashMap};
use zbus::zvariant::{OwnedObjectPath, OwnedValue, Value};

pub type Props = HashMap<String, OwnedValue>;
type Interfaces = HashMap<String, Props>;

const PROPERTIES: &str = "org.freedesktop.DBus.Properties";
const MANAGER: &str = "org.freedesktop.DBus.ObjectManager";

pub struct Objects {
    service: String,
    root: String,
    all: BTreeMap<String, Interfaces>,
}

#[derive(Debug, PartialEq)]
pub enum Change {
    /// interfaces of the object came
    Added(String),
    /// interfaces of the object went
    Removed(String),
    /// properties of an object that is known, by their names
    Properties { path: String, interface: String, names: Vec<String> },
}

impl Objects {
    /// Of SERVICE, the object ROOT and those below it.
    pub fn new(service: &str, root: &str) -> Objects {
        Objects { service: service.into(), root: root.into(), all: BTreeMap::new() }
    }

    /// Listens to what changes, with KEY: for signal(). Once: it goes on when the service comes again.
    pub fn listen<K: Clone>(&self, bus: &mut Bus<K>, key: &K) -> Result<()> {
        for (interface, signal, below) in [(PROPERTIES, "PropertiesChanged", true), (MANAGER, "InterfacesAdded", false), (MANAGER, "InterfacesRemoved", false)]
        {
            let (sender, path) = (Some(&*self.service), Some(&*self.root));
            bus.listen(key.clone(), &Rule { sender, path, below, interface: Some(interface), signal: Some(signal) })?;
        }
        Ok(())
    }

    /// Asks the object manager for everything, with KEY: its answer is for managed().
    pub fn ask_all<K: Clone>(&self, bus: &mut Bus<K>, key: K) {
        bus.call(key, Call::new(&self.service, &self.root, MANAGER, "GetManagedObjects").no_start(), &());
    }

    /// Asks for the properties of one object's INTERFACE, with KEY: the answer is for properties().
    pub fn ask_one<K: Clone>(&self, bus: &mut Bus<K>, key: K, path: &str, interface: &str) {
        bus.call(key, Call::new(&self.service, path, PROPERTIES, "GetAll").no_start(), &(interface,));
    }

    /// The answer to ask_all().
    pub fn managed(&mut self, answer: &Message) -> std::result::Result<(), CallError> {
        for (path, interfaces) in body::<HashMap<OwnedObjectPath, Interfaces>>(answer)? {
            self.all.entry(path.to_string()).or_default().extend(interfaces);
        }
        Ok(())
    }

    /// The answer to ask_one().
    pub fn properties(&mut self, path: &str, interface: &str, answer: &Message) -> std::result::Result<(), CallError> {
        let all = body::<Props>(answer)?;
        self.all.entry(path.into()).or_default().insert(interface.into(), all);
        Ok(())
    }

    /// A signal of listen(): what it changed; none: nothing that is known here, or no signal of that form.
    pub fn signal(&mut self, m: &Message) -> Option<Change> {
        let header = m.header();
        match header.member()?.as_str() {
            "PropertiesChanged" => {
                let path = header.path()?.to_string();
                let (interface, changed, gone) = body::<(String, Props, Vec<String>)>(m).ok()?;
                let there = self.all.get_mut(&path)?.get_mut(&interface)?;
                let names = changed.keys().chain(&gone).cloned().collect();
                there.retain(|name, _| !gone.contains(name));
                there.extend(changed);
                Some(Change::Properties { path, interface, names })
            }
            "InterfacesAdded" => {
                let (path, interfaces) = body::<(OwnedObjectPath, Interfaces)>(m).ok()?;
                if path.as_str() != self.root && !is_below(&path, &self.root) {
                    return None;
                }
                self.all.entry(path.to_string()).or_default().extend(interfaces);
                Some(Change::Added(path.to_string()))
            }
            "InterfacesRemoved" => {
                let (path, interfaces) = body::<(OwnedObjectPath, Vec<String>)>(m).ok()?;
                let there = self.all.get_mut(path.as_str())?;
                there.retain(|name, _| !interfaces.contains(name));
                if there.is_empty() {
                    self.all.remove(path.as_str());
                }
                Some(Change::Removed(path.to_string()))
            }
            _ => None,
        }
    }

    /// The service is gone.
    pub fn clear(&mut self) {
        self.all.clear();
    }

    /// An object that is no longer of interest.
    pub fn forget(&mut self, path: &str) {
        self.all.remove(path);
    }

    /// The objects with INTERFACE, in the order of their paths.
    pub fn with<'a>(&'a self, interface: &'a str) -> impl Iterator<Item = &'a str> {
        self.all.iter().filter(move |(_, i)| i.contains_key(interface)).map(|(path, _)| &**path)
    }

    pub fn has(&self, path: &str, interface: &str) -> bool {
        self.all.get(path).is_some_and(|i| i.contains_key(interface))
    }

    pub fn value(&self, path: &str, interface: &str, name: &str) -> Option<&Value<'static>> {
        self.all.get(path)?.get(interface)?.get(name).map(|v| &**v)
    }

    /// A property, if it is there and a T: `get::<u32>(path, interface, "State")`.
    pub fn get<'a, T: TryFrom<&'a Value<'a>>>(&'a self, path: &str, interface: &str, name: &str) -> Option<T> {
        T::try_from(self.value(path, interface, name)?).ok()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const P: &str = "/there/one";

    fn signal(path: &str, interface: &str, name: &str, body: &(impl serde::Serialize + zbus::zvariant::DynamicType)) -> Message {
        Message::signal(path, interface, name).unwrap().build(body).unwrap()
    }

    fn props(all: &[(&str, Value)]) -> Props {
        all.iter().map(|(n, v)| (n.to_string(), v.try_to_owned().unwrap())).collect()
    }

    fn added(o: &mut Objects, path: &str) -> Option<Change> {
        let interfaces = HashMap::from([("a.B", props(&[("State", 3i32.into()), ("Name", "x".into())])), ("a.C", props(&[]))]);
        o.signal(&signal("/there", MANAGER, "InterfacesAdded", &(OwnedObjectPath::try_from(path).unwrap(), interfaces)))
    }

    #[test]
    fn follows_what_comes() {
        let mut o = Objects::new("a.Service", "/there");
        assert_eq!(added(&mut o, P), Some(Change::Added(P.into())));
        assert_eq!(added(&mut o, "/elsewhere"), None);
        assert_eq!(added(&mut o, "/therefore"), None);
        assert_eq!((o.get::<i32>(P, "a.B", "State"), o.get::<u32>(P, "a.B", "State"), o.get::<&str>(P, "a.B", "Name")), (Some(3), None, Some("x")));
        assert_eq!(o.with("a.B").collect::<Vec<_>>(), [P]);
        let change = signal(P, PROPERTIES, "PropertiesChanged", &("a.B", props(&[("State", 4i32.into())]), vec!["Name"]));
        let Some(Change::Properties { mut names, .. }) = o.signal(&change) else { panic!() };
        names.sort();
        assert_eq!(names, ["Name", "State"]);
        assert_eq!((o.get::<i32>(P, "a.B", "State"), o.value(P, "a.B", "Name")), (Some(4), None));
        let gone = |i: &[&str]| signal("/there", MANAGER, "InterfacesRemoved", &(OwnedObjectPath::try_from(P).unwrap(), i.to_vec()));
        assert_eq!(o.signal(&gone(&["a.B"])), Some(Change::Removed(P.into())));
        assert!(o.with("a.B").next().is_none() && o.with("a.C").next().is_some());
        o.signal(&gone(&["a.C"]));
        assert!(o.all.is_empty() && o.signal(&gone(&["a.C"])).is_none());
    }

    #[test]
    fn another_form_changes_nothing() {
        let mut o = Objects::new("a.Service", "/there");
        added(&mut o, P);
        for m in [
            signal(P, PROPERTIES, "PropertiesChanged", &("a.B", 7u32)),
            signal(P, PROPERTIES, "PropertiesChanged", &()),
            signal("/there/none", PROPERTIES, "PropertiesChanged", &("a.B", props(&[("State", 9i32.into())]), Vec::<String>::new())),
            signal(P, PROPERTIES, "PropertiesChanged", &("a.None", props(&[("State", 9i32.into())]), Vec::<String>::new())),
            signal("/there", MANAGER, "InterfacesRemoved", &(P, vec!["a.B"])),
            signal("/there", MANAGER, "Other", &()),
        ] {
            assert_eq!(o.signal(&m), None);
        }
        assert_eq!(o.get::<i32>(P, "a.B", "State"), Some(3));
        let answer = signal(P, "a.B", "Answer", &(1u32,));
        assert!(o.managed(&answer).is_err() && o.properties(P, "a.B", &answer).is_err());
        assert_eq!(o.get::<i32>(P, "a.B", "State"), Some(3));
    }
}
