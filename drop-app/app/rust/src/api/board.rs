use flutter_rust_bridge::frb;
use std::sync::Mutex;
use yrs::{Array, Doc, Transact, Update, StateVector, ReadTxn, Out};
use yrs::updates::decoder::Decode;
use std::collections::HashMap;

lazy_static::lazy_static! {
    static ref BOARD_DOCS: Mutex<HashMap<String, Doc>> = Mutex::new(HashMap::new());
}

#[frb]
#[derive(Clone, Debug)]
pub struct StrokePoint {
    pub x: f64,
    pub y: f64,
}

#[frb]
#[derive(Clone, Debug)]
pub struct Stroke {
    pub points: Vec<StrokePoint>,
    pub color: String, // Hex color
    pub width: f64,
}

#[frb(sync)]
pub fn init_board(conversation_id: String) {
    let mut docs = BOARD_DOCS.lock().unwrap();
    if !docs.contains_key(&conversation_id) {
        docs.insert(conversation_id.clone(), Doc::new());
    }
}

#[frb(sync)]
pub fn add_stroke(conversation_id: String, stroke: Stroke) -> Vec<u8> {
    let mut docs = BOARD_DOCS.lock().unwrap();
    if !docs.contains_key(&conversation_id) {
        docs.insert(conversation_id.clone(), Doc::new());
    }
    let doc = docs.get(&conversation_id).unwrap();
    
    let strokes_array = doc.get_or_insert_array("strokes");
    let mut txn = doc.transact_mut();
    
    let points_json: Vec<serde_json::Value> = stroke.points.iter().map(|p| {
        serde_json::json!({"x": p.x, "y": p.y})
    }).collect();

    let stroke_json = serde_json::json!({
        "points": points_json,
        "color": stroke.color,
        "width": stroke.width
    }).to_string();
    
    strokes_array.push_back(&mut txn, stroke_json);
    
    txn.encode_update_v1()
}

#[frb(sync)]
pub fn get_board_update(conversation_id: String) -> Vec<u8> {
    let mut docs = BOARD_DOCS.lock().unwrap();
    if !docs.contains_key(&conversation_id) {
        docs.insert(conversation_id.clone(), Doc::new());
    }
    let doc = docs.get(&conversation_id).unwrap();
    let txn = doc.transact();
    txn.encode_diff_v1(&StateVector::default())
}

#[frb(sync)]
pub fn apply_board_update(conversation_id: String, update: Vec<u8>) {
    let mut docs = BOARD_DOCS.lock().unwrap();
    if !docs.contains_key(&conversation_id) {
        docs.insert(conversation_id.clone(), Doc::new());
    }
    let doc = docs.get(&conversation_id).unwrap();
    let mut txn = doc.transact_mut();
    if let Ok(u) = Update::decode_v1(&update) {
        txn.apply_update(u);
    }
}

#[frb(sync)]
pub fn clear_board(conversation_id: String) -> Vec<u8> {
    let mut docs = BOARD_DOCS.lock().unwrap();
    if !docs.contains_key(&conversation_id) {
        docs.insert(conversation_id.clone(), Doc::new());
    }
    let doc = docs.get(&conversation_id).unwrap();
    
    let strokes_array = doc.get_or_insert_array("strokes");
    let mut txn = doc.transact_mut();
    
    let len = strokes_array.len(&txn);
    strokes_array.remove_range(&mut txn, 0, len);
    
    txn.encode_update_v1()
}

#[frb(sync)]
pub fn get_strokes(conversation_id: String) -> Vec<Stroke> {
    let docs = BOARD_DOCS.lock().unwrap();
    if let Some(doc) = docs.get(&conversation_id) {
        let strokes_array = doc.get_or_insert_array("strokes");
        let txn = doc.transact();
        
        let mut result = Vec::new();
        for val in strokes_array.iter(&txn) {
            if let Out::Any(yrs::Any::String(s)) = val {
                if let Ok(parsed) = serde_json::from_str::<serde_json::Value>(&s) {
                    let mut points = Vec::new();
                    if let Some(pts) = parsed["points"].as_array() {
                        for p in pts {
                            points.push(StrokePoint {
                                x: p["x"].as_f64().unwrap_or(0.0),
                                y: p["y"].as_f64().unwrap_or(0.0),
                            });
                        }
                    }
                    result.push(Stroke {
                        points,
                        color: parsed["color"].as_str().unwrap_or("#FFFFFF").to_string(),
                        width: parsed["width"].as_f64().unwrap_or(2.0),
                    });
                }
            }
        }
        result
    } else {
        Vec::new()
    }
}
